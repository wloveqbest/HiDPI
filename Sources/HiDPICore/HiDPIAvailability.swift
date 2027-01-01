/// 根据候选档位的实际渲染比例和系统原生标记分类。仅凭配置条目无法判断是否原生。
public enum HiDPIAvailability: String, Equatable, Sendable {
  case native = "原生 HiDPI"
  case scaled = "缩放 HiDPI"
  case missing = "无 HiDPI"

  public init(mode: AirMode?, isNative: Bool) {
    guard mode?.hiDPI == true else {
      self = .missing
      return
    }
    self = isNative ? .native : .scaled
  }

  public var detail: String {
    switch self {
    case .native: return "使用 2× 渲染，系统将此模式标记为面板原生模式。"
    case .scaled: return "使用 2× 渲染，系统未将此模式标记为面板原生模式。"
    case .missing: return "当前档位没有可用的 2× 渲染模式。"
    }
  }
}
