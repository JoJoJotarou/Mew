import Platform

/// All services injected from the app's composition root (`MainApp`). Group services by
/// domain here so `AppModel.init` does not grow an argument per service.
@MainActor
public struct AppServices {
    public let platform: PlatformServices

    public init(platform: PlatformServices) {
        self.platform = platform
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock()
        ) -> Self {
            Self(platform: platform)
        }
    #endif
}
