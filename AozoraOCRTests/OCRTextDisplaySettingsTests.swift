import Foundation
import Testing
@testable import AozoraOCR

@MainActor
struct OCRTextDisplaySettingsTests {
    @Test func fontSizeClampsPersistsAndResets() throws {
        let suite = "OCRTextDisplayTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = OCRTextDisplaySettings(defaults: defaults)
        #expect(settings.fontSize == 14)
        settings.increase()
        #expect(OCRTextDisplaySettings(defaults: defaults).fontSize == 16)
        for _ in 0..<100 { settings.increase() }
        #expect(settings.fontSize == 48)
        #expect(!settings.canIncrease)
        for _ in 0..<100 { settings.decrease() }
        #expect(settings.fontSize == 10)
        #expect(!settings.canDecrease)
        settings.reset()
        #expect(settings.fontSize == 14)
        defaults.set(100, forKey: OCRTextDisplaySettings.defaultsKey)
        #expect(OCRTextDisplaySettings(defaults: defaults).fontSize == 48)
        defaults.set(-20, forKey: OCRTextDisplaySettings.defaultsKey)
        #expect(OCRTextDisplaySettings(defaults: defaults).fontSize == 10)
    }
}
