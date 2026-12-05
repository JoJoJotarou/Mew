import AppKit
import Platform
import RenderSupport
import Testing

@testable import MainWindowFeature

@MainActor
struct MainWindowViewRenderTests {
    @Test(arguments: MainWindowPage.allCases)
    func pages(_ page: MainWindowPage) throws {
        let size = CGSize(width: 980, height: 640)
        for (tone, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let model = MainWindowModel(clock: MockClock())
            try render(
                MainWindowView(model: model, page: page, runsPrototype: false),
                size: size, appearance: appearance, inWindow: true,
                function: "\(page.rawValue)-\(tone)"
            )
        }
    }
}
