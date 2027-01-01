// Short-lived, separate from LoginWindow mirroring. The caller supplies a
// local account UUID, never a path, an ACL or the identity to grant access to.
#define _DARWIN_C_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <membership.h>
#include <os/log.h>
#include <pwd.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/acl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <uuid/uuid.h>

#define RECEIPT "pro.local.hidpi.air.wallpaper."
enum { Base, Account, Image, Count };
typedef struct { uint64_t inode, seconds, nanos; } Stamp;
typedef struct { char magic[8]; Stamp owned[Count]; } Receipt;
typedef struct {
  int fd;
  struct stat stat;
  acl_t grant;
} Target;

static bool canonicalUUID(const char *text, uuid_t uuid) {
  uuid_string_t formatted;
  if (strlen(text) != 36 || uuid_parse(text, uuid)) return false;
  uuid_unparse_upper(uuid, formatted);
  return !strcmp(text, formatted);
}

static bool localUser(const uuid_t uuid) {
  id_t id;
  int type, member;
  uuid_t check, local;
  struct group *group = getgrnam("localaccounts");
  return group && !mbr_gid_to_uuid(group->gr_gid, local) &&
    !mbr_uuid_to_id(uuid, &id, &type) && type == ID_TYPE_UID && id >= 501 && id < 60000 &&
    getpwuid(id) && !mbr_uid_to_uuid(id, check) && !uuid_compare(uuid, check) &&
    !mbr_check_membership(uuid, local, &member) && member == 1;
}

static acl_t buildACL(const uuid_t agent, acl_perm_t permission) {
  acl_entry_t entry;
  acl_t acl = acl_init(1);
  if (!acl) return NULL;
  if (acl_create_entry(&acl, &entry) || acl_set_tag_type(entry, ACL_EXTENDED_ALLOW) ||
      acl_set_qualifier(entry, agent) || acl_set_permset_mask_np(entry, permission)) {
    acl_free(acl);
    return NULL;
  }
  return acl;
}

// Compare complete external ACLs including flags, inheritance and ordering.
// Only an empty ACL or a single exact, non-inheriting entry is eligible.
typedef enum { Empty, Exact, Other } Access;
static Access accessKind(int fd, acl_t grant) {
  acl_t found = acl_get_fd(fd);
  if (!found) return errno == ENOENT ? Empty : Other;
  uint64_t actual[16], expected[16];
  ssize_t size = acl_copy_ext(actual, found, sizeof(actual));
  acl_free(found);
  if (size <= 0) return Other;
  if (grant && acl_copy_ext(expected, grant, sizeof(expected)) == size &&
      !memcmp(actual, expected, size)) return Exact;
  acl_t empty = acl_init(0);
  if (!empty) return Other;
  bool match = acl_copy_ext(expected, empty, sizeof(expected)) == size &&
               !memcmp(actual, expected, size);
  acl_free(empty);
  return match ? Empty : Other;
}

static Stamp stamp(const struct stat *s) {
  return (Stamp){ s->st_ino, s->st_birthtimespec.tv_sec, s->st_birthtimespec.tv_nsec };
}

static bool matches(const struct stat *s, Stamp saved) {
  Stamp current = stamp(s);
  return !memcmp(&current, &saved, sizeof(saved));
}

static bool safe(const struct stat *s, const struct stat *db, bool directory) {
  return s->st_uid == db->st_uid && s->st_gid == db->st_gid && s->st_dev == db->st_dev &&
    !(s->st_mode & 07022) && (directory ? S_ISDIR(s->st_mode) :
                             (S_ISREG(s->st_mode) && s->st_nlink == 1));
}

static bool completePNG(const Target *png) {
  static const unsigned char header[] = "\211PNG\r\n\032\n\0\0\0\rIHDR";
  static const unsigned char end[] = "\0\0\0\0IEND\256B\140\202";
  unsigned char data[16];
  off_t size = png->stat.st_size;
  return size >= 57 && pread(png->fd, data, 16, 0) == 16 && !memcmp(data, header, 16) &&
         pread(png->fd, data, 12, size - 12) == 12 && !memcmp(data, end, 12);
}

static bool stillCurrent(int parent, const char *name, const Target *item) {
  struct stat s;
  return !fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) && s.st_dev == item->stat.st_dev &&
    matches(&s, stamp(&item->stat)) && s.st_mode == item->stat.st_mode &&
    s.st_uid == item->stat.st_uid && s.st_gid == item->stat.st_gid &&
    s.st_nlink == item->stat.st_nlink && s.st_size == item->stat.st_size;
}

static bool clearGrant(const Target *item) {
  if (accessKind(item->fd, item->grant) != Exact) return false;
  acl_t empty = acl_init(0);
  if (!empty) return false;
  bool ok = !acl_set_fd(item->fd, empty) && accessKind(item->fd, item->grant) == Empty;
  acl_free(empty);
  return ok;
}

static bool saveReceipt(int fd, const Receipt *receipt) {
  return pwrite(fd, receipt, sizeof(*receipt), 0) == sizeof(*receipt) && !fsync(fd);
}

// launchd returns zero for both a deferred export and a successful repair.
// Publish only a fixed outcome token, never image data, paths or ACL details.
// This diagnostic file is separate from the root-only authority for removal.
static bool recordResult(int db, const struct stat *root, const char *user, const char *value) {
  char name[sizeof(RECEIPT) + 36 + 5];
  snprintf(name, sizeof(name), RECEIPT "%s.last", user);
  const int flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC;
  int fd = openat(db, name, flags);
  bool created = fd < 0 && errno == ENOENT && value != NULL;
  if (created) fd = openat(db, name, flags | O_CREAT | O_EXCL, 0600);
  if (fd < 0) return !value && errno == ENOENT;
  bool ok = false;
  struct stat s;
  char prior[8];
  if (flock(fd, LOCK_EX | LOCK_NB) || fstat(fd, &s) || !safe(&s, root, false) ||
      accessKind(fd, NULL) != Empty) goto done;
  if (!created) {
    if ((s.st_mode & 0777) != 0644 || s.st_size != 8 || pread(fd, prior, 8, 0) != 8 ||
        (memcmp(prior, "HDP1WAIT", 8) && memcmp(prior, "HDP1DONE", 8) &&
         memcmp(prior, "HDP1PASS", 8))) goto done;
    if (!value) {
      ok = !unlinkat(db, name, 0);
      goto done;
    }
  }
  ok = pwrite(fd, value, 8, 0) == 8 && (!created || !fchmod(fd, 0644));
  if (!ok && created) unlinkat(db, name, 0);
done:
  close(fd);
  return ok;
}

// Open each component relative to its verified parent. The root-only receipt
// is also the lock between install, events and uninstall. Only the caller of
// this function selects the database directory (a private fixture in tests).
static int maintain(int db, const char *user, const uuid_t agent, bool remove) {
  int result = 1;
  const int flags = O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK;
  const char *names[Count] = {"Wallpapers", user, "Wallpaper.png"};
  char name[sizeof(RECEIPT) + 36];
  snprintf(name, sizeof(name), RECEIPT "%s", user);
  struct stat root, info;
  if (fstat(db, &root) || !S_ISDIR(root.st_mode) || (root.st_mode & 0022)) return 1;
  int state = openat(db, name, O_RDWR | flags);
  bool isNew = state < 0 && errno == ENOENT && !remove;
  if (isNew) state = openat(db, name, O_RDWR | flags | O_CREAT | O_EXCL, 0600);
  if (state < 0) return remove && errno == ENOENT && recordResult(db, &root, user, NULL) ? 0 : 1;
  Target items[Count] = {{.fd = -1}, {.fd = -1}, {.fd = -1}};
  const char *outcome = "HDP1WAIT";
  Receipt before = {.magic = "HIDPI-W1"};
  if (flock(state, LOCK_EX | LOCK_NB) || fstat(state, &info) ||
      !safe(&info, &root, false) || (info.st_mode & 0777) != 0600 ||
      accessKind(state, NULL) != Empty) goto done;
  if (!isNew) {
    if (info.st_size != sizeof(before) ||
        pread(state, &before, sizeof(before), 0) != sizeof(before) ||
        memcmp(before.magic, "HIDPI-W1", 8)) goto done;
  } else if (!saveReceipt(state, &before)) goto done;

  Receipt next = before;
  unsigned changes = 0, applied = 0;
  // Do not inspect or touch unrelated replacements at uninstall. In
  // particular, an empty receipt only requires removing the receipt itself.
  int last = Image;
  if (remove) while (last >= Base && !before.owned[last].inode) --last;
  for (int i = 0; i <= last; ++i) {
    Target *item = &items[i];
    int parent = i == Base ? db : items[i-1].fd;
    item->fd = openat(parent, names[i], O_RDONLY | flags | (i == Image ? 0 : O_DIRECTORY));
    if (item->fd < 0) {
      if (errno != ENOENT) goto done;
      if (remove) break; // A missing image does not preclude undoing directory ACLs.
      result = 0;
      goto done;
    }
    if (fstat(item->fd, &item->stat) || !safe(&item->stat, &root, i != Image)) goto done;
    if (remove && !matches(&item->stat, before.owned[i])) continue;
    item->grant = buildACL(agent, i == Image ? ACL_READ_DATA : ACL_SEARCH);
    if (!item->grant) goto done;
    Access current = accessKind(item->fd, item->grant);
    if (current == Other) goto done;
    if (remove) {
      if (current == Exact) changes |= 1u << i;
      continue;
    }
    if (!matches(&item->stat, before.owned[i]) || current == Empty)
      next.owned[i] = (Stamp){0}; // Do not adopt a pre-existing manual repair.
    if (current == Exact) continue;
    // With no ACL, root:wheel and owner-only mode deny the non-root agent
    // access unconditionally. Do not guess at other group or policy setups.
    mode_t mode = item->stat.st_mode & 0777;
    if (mode & (i == Image ? S_IROTH : S_IXOTH)) continue;
    if (mode != (i == Image ? 0600 : 0700)) goto done;
    next.owned[i] = stamp(&item->stat);
    changes |= 1u << i;
  }
  if (remove) {
    for (int i = Image; i >= Base; --i)
      if ((changes & (1u << i)) && !clearGrant(&items[i])) goto done;
    if (!recordResult(db, &root, user, NULL)) goto done;
    result = unlinkat(db, name, 0) ? 1 : 0;
    goto done;
  }
  if (!completePNG(&items[Image])) { result = 0; goto done; }
  // Persist intent before any grant. A crash can leave an empty ACL in a
  // recorded slot; cleanup only removes an exact match on the same object.
  if (memcmp(&before, &next, sizeof(next)) && !saveReceipt(state, &next)) goto done;
  for (int i = Image; i >= Base; --i) {
    Target *item = &items[i];
    if (!stillCurrent(i == Base ? db : items[i-1].fd, names[i], item)) goto rollback;
    if (!(changes & (1u << i))) continue;
    if (accessKind(item->fd, item->grant) != Empty || acl_set_fd(item->fd, item->grant))
      goto rollback;
    applied |= 1u << i;
    if (accessKind(item->fd, item->grant) != Exact) goto rollback;
  }
  if (changes) os_log(OS_LOG_DEFAULT, "HiDPI login wallpaper: repaired (mask %{public}u)", changes);
  else if (isNew) os_log(OS_LOG_DEFAULT, "HiDPI login wallpaper: initial check passed, no changes");
  outcome = changes ? "HDP1DONE" : "HDP1PASS";
  result = 0;
  goto done;

rollback:
  for (int i = Base; i < Count; ++i)
    if ((applied & (1u << i)) && !clearGrant(&items[i])) goto done;
  if (changes) saveReceipt(state, &before);
done:
  if (!remove && !result && !recordResult(db, &root, user, outcome)) result = 1;
  for (int i = Base; i < Count; ++i) {
    if (items[i].grant) acl_free(items[i].grant);
    if (items[i].fd >= 0) close(items[i].fd);
  }
  close(state);
  return result;
}

int wallpaper_main(int argc, char **argv) {
  uuid_t uuid, agent;
  if (argc != 3 || !canonicalUUID(argv[2], uuid)) return 64;
  bool remove = !strcmp(argv[1], "--wallpaper-remove");
  if (!remove && strcmp(argv[1], "--wallpaper")) return 64;
  if (getuid() || geteuid()) return 77;
  if (!remove && !localUser(uuid)) {
    os_log(OS_LOG_DEFAULT, "HiDPI login wallpaper: local user unavailable");
    return 78; // Do not mistake a previous successful check for this attempt.
  }
  struct passwd *service = getpwnam("_securityagent");
  if (!service || service->pw_uid != 92 || mbr_uid_to_uuid(service->pw_uid, agent)) return 1;
  int db = open("/private/var/db", O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY);
  if (db < 0) return 1;
  struct stat s;
  int result = 1;
  if (!fstat(db, &s) && s.st_uid == 0 && s.st_gid == 0)
    result = maintain(db, argv[2], agent, remove);
  close(db);
  if (result) os_log_error(OS_LOG_DEFAULT, "HiDPI login wallpaper: unsafe item or permission error");
  return result;
}
