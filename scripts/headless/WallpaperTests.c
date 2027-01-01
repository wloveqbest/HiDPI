// Non-root tests exercise the real Darwin ACL APIs on disposable objects.
// No launchd job, system wallpaper, admin prompt, or display is involved.
#include "Wallpaper.c"
#include <assert.h>
#include <stdlib.h>

static const char user[] = "12345678-1234-4ABC-8DEF-123456789ABC";
static const char state[] = RECEIPT "12345678-1234-4ABC-8DEF-123456789ABC";
static const char result[] = RECEIPT "12345678-1234-4ABC-8DEF-123456789ABC.last";
static const char image[] = "Wallpaper.png";
static uuid_t agent;
static int db, base, account, png;
static acl_t searchACL, readACL;

static int writeImage(void) {
  static const unsigned char bytes[] =
    "\211PNG\r\n\032\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\10\4\0\0\0\265\34\14\2"
    "\0\0\0\13IDAT\170\332\143\374\377\37\0\3\3\2\0\357\242\247\133"
    "\0\0\0\0IEND\256B\140\202";
  int fd = openat(account, image, O_CREAT | O_EXCL | O_RDWR, 0600);
  assert(fd >= 0 && write(fd, bytes, sizeof(bytes)-1) == sizeof(bytes)-1);
  return fd;
}

static void expect(Access parent, Access directory, Access file) {
  assert(accessKind(base, searchACL) == parent);
  assert(accessKind(account, searchACL) == directory);
  assert(accessKind(png, readACL) == file);
}

static int repair(void) { return maintain(db, user, agent, false); }
static int uninstall(void) { return maintain(db, user, agent, true); }

static void expectResult(const char *token) {
  int fd = openat(db, result, O_RDONLY | O_NOFOLLOW);
  if (!token) { assert(fd == -1 && errno == ENOENT); return; }
  char bytes[9];
  struct stat info;
  assert(fd >= 0 && !fstat(fd, &info) && (info.st_mode & 0777) == 0644);
  assert(read(fd, bytes, sizeof(bytes)) == 8 && !memcmp(bytes, token, 8));
  close(fd);
}

int main(void) {
  assert(getuid() != 0 && geteuid() != 0);
  umask(077);
  char *args[] = {"helper", "--wallpaper", (char *)user};
  assert(wallpaper_main(3, args) == 77);
  assert(wallpaper_main(2, args) == 64);
  args[2] = "../Wallpaper.png";
  assert(wallpaper_main(3, args) == 64);
  args[2] = "12345678-1234-4abc-8def-123456789abc";
  assert(wallpaper_main(3, args) == 64);
  assert(!mbr_uid_to_uuid(92, agent));
  searchACL = buildACL(agent, ACL_SEARCH);
  readACL = buildACL(agent, ACL_READ_DATA);
  assert(searchACL && readACL);
  char path[] = "/private/tmp/HiDPI-wallpaper.XXXXXX";
  assert(mkdtemp(path));
  db = open(path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY);
  assert(db >= 0 && !uninstall() && !repair() && !uninstall());
  assert(!mkdirat(db, "Wallpapers", 0700));
  base = openat(db, "Wallpapers", O_DIRECTORY | O_RDONLY);
  assert(base >= 0 && !mkdirat(base, user, 0700));
  account = openat(base, user, O_DIRECTORY | O_RDONLY);
  assert(account >= 0 && !repair());
  expectResult("HDP1WAIT");
  png = writeImage();
  expect(Empty, Empty, Empty);
  assert(!repair());
  expectResult("HDP1DONE");
  expect(Exact, Exact, Exact);
  assert(!repair());
  expectResult("HDP1PASS");
  expect(Exact, Exact, Exact);
  struct stat s;
  assert(!fstat(png, &s) && (s.st_mode & 0777) == 0600);
  assert(!fstatat(db, state, &s, AT_SYMLINK_NOFOLLOW) && (s.st_mode & 0777) == 0600);
  // An export replaces the file; the next run must repair the new inode.
  assert(!unlinkat(account, image, 0));
  int replacement = writeImage();
  close(png);
  png = replacement;
  expect(Exact, Exact, Empty);
  assert(!repair());
  expect(Exact, Exact, Exact);
  assert(!uninstall() && !uninstall());
  expectResult(NULL);
  expect(Empty, Empty, Empty);
  assert(fstatat(db, state, &s, 0) == -1 && errno == ENOENT);

  // Preserve an earlier manual repair, even after exporting another image.
  assert(!acl_set_fd(base, searchACL) && !acl_set_fd(account, searchACL));
  assert(!acl_set_fd(png, readACL) && !repair() && !uninstall());
  expect(Exact, Exact, Exact);
  assert(!repair() && !unlinkat(account, image, 0));
  close(png);
  png = writeImage();
  assert(!repair());
  expect(Exact, Exact, Exact);
  assert(!uninstall());
  expect(Exact, Exact, Empty);
  acl_t empty = acl_init(0);
  assert(empty && !acl_set_fd(base, empty) && !acl_set_fd(account, empty));

  // No grant if owner-only modes are absent, or an ACL already exists.
  assert(!fchmod(base, 0755) && !fchmod(account, 0755) && !fchmod(png, 0644));
  assert(!repair() && !uninstall());
  expect(Empty, Empty, Empty);
  assert(!fchmod(base, 0700) && !fchmod(account, 0700) && !fchmod(png, 0600));
  assert(!acl_set_fd(png, searchACL) && repair() && !uninstall());
  expect(Empty, Empty, Other);
  assert(!acl_set_fd(png, empty));
  assert(!fchmod(png, 0666) && repair() && !fchmod(png, 0600));
  assert(!linkat(account, image, account, "hardlink", 0) && repair());
  assert(!unlinkat(account, "hardlink", 0));
  assert(!ftruncate(png, 16) && !repair());
  expectResult("HDP1WAIT");
  expect(Empty, Empty, Empty);
  assert(!unlinkat(account, image, 0) && !symlinkat("unrelated", account, image));
  assert(repair() && !uninstall() && !unlinkat(account, image, 0));
  close(png);
  png = writeImage();
  assert(!symlinkat("unrelated", db, state) && repair() && uninstall());
  assert(!unlinkat(db, state, 0));
  int foreign = openat(db, state, O_RDWR | O_CREAT | O_EXCL, 0600);
  assert(foreign >= 0 && repair() && uninstall());
  assert(!fstat(foreign, &s) && !s.st_size && !unlinkat(db, state, 0));
  close(foreign);
  expect(Empty, Empty, Empty);
  assert(!symlinkat("unrelated", db, result));
  assert(uninstall() && !unlinkat(db, result, 0));
  int unknown = openat(db, result, O_WRONLY | O_CREAT | O_EXCL, 0600);
  assert(unknown >= 0 && write(unknown, "foreign!", 8) == 8 && !fchmod(unknown, 0644));
  close(unknown);
  assert(uninstall());
  expectResult("foreign!");
  assert(!unlinkat(db, result, 0));

  // Never remove a matching but unowned grant on a replacement object.
  assert(!repair() && !unlinkat(account, image, 0));
  replacement = writeImage();
  close(png);
  png = replacement;
  assert(!acl_set_fd(png, readACL) && !uninstall());
  expect(Empty, Empty, Exact);
  assert(!acl_set_fd(png, empty) && !repair());
  assert(!acl_set_fd(png, searchACL) && uninstall());
  expect(Exact, Exact, Other);
  assert(!unlinkat(account, image, 0) && !uninstall());
  expect(Empty, Empty, Other);
  acl_free(empty);
  acl_free(readACL);
  acl_free(searchACL);
  close(png);
  close(account);
  assert(!unlinkat(base, user, AT_REMOVEDIR));
  close(base);
  assert(!unlinkat(db, "Wallpapers", AT_REMOVEDIR));
  close(db);
  assert(!rmdir(path));
  puts("Wallpaper ACL OK: fresh, repeated, replacement, missing, manual, conflicts, links, remove");
  return 0;
}
