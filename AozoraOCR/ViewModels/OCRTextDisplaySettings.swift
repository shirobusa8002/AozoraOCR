import Combine
import Foundation

@MainActor
final class OCRTextDisplaySettings: ObservableObject {
    static let defaultsKey = "ocrResultFontSize"
    static let standardSize = 14.0
    static let range = 10.0...48.0
    @Published private(set) var fontSize: Double
    private let defaults: UserDefaults
    var canIncrease: Bool { fontSize < Self.range.upperBound }
    var canDecrease: Bool { fontSize > Self.range.lowerBound }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = (defaults.object(forKey: Self.defaultsKey) as? NSNumber)?.doubleValue ?? Self.standardSize
        fontSize = saved.isFinite ? min(Self.range.upperBound, max(Self.range.lowerBound, saved)) : Self.standardSize
    }
    func increase() { setSize(fontSize + 2) }
    func decrease() { setSize(fontSize - 2) }
    func reset() { setSize(Self.standardSize) }
    private func setSize(_ value: Double) {
        fontSize = min(Self.range.upperBound, max(Self.range.lowerBound, value))
        defaults.set(fontSize, forKey: Self.defaultsKey)
    }
}
