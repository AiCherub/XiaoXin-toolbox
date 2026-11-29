import Foundation

// Looks up UI text in the app bundle's Localizable.strings (en / zh-Hans). Inside tbctl there
// is no bundle, so the English key comes back unchanged.
// Keys are the English text; format keys use %@ / %d / %.1f placeholders.

public func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

public func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}
