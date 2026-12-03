import Foundation
import Darwin
import Observation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case german = "de"
    case english = "en"

    public var id: String { rawValue }
    public var nativeName: String { self == .german ? "Deutsch" : "English" }
    public var locale: Locale { Locale(identifier: self == .german ? "de_DE" : "en_US") }
}

/// SwiftUI tracks lookups even in leaf views that never read the workbench or the locale environment.
private final class LanguagePreference: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let key = "vector.app.language"

    var value: AppLanguage {
        get {
            registrar.access(self, keyPath: \.value)
            return UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? .german
        }
        set {
            registrar.withMutation(of: self, keyPath: \.value) {
                UserDefaults.standard.set(newValue.rawValue, forKey: key)
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            }
        }
    }
}

/// Shared by the diagnostic engine and interface so errors and measurements
/// use the same explicitly selected language. UserDefaults is thread-safe.
public enum L10n {
    private static let preference = LanguagePreference()
    private static let bundles: [AppLanguage: Bundle] = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.compactMap { language in
        guard let path = Bundle.module.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return nil }
        return (language, bundle)
    })

    public static var language: AppLanguage {
        get { preference.value }
        set { preference.value = newValue }
    }

    public static var locale: Locale {
        language.locale
    }

    public static func synchronizeNativeLanguage() {
        UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
    }

    public static func text(_ key: String, table: String = "Localizable", language requestedLanguage: AppLanguage? = nil) -> String {
        guard let bundle = bundles[requestedLanguage ?? language] else { return key }
        return bundle.localizedString(forKey: key, value: key, table: table)
    }

    public static func format(_ key: String, table: String = "Localizable", _ arguments: CVarArg...) -> String {
        String(format: text(key, table: table), locale: locale, arguments: arguments)
    }

    public static func number(_ value: Double, decimals: Int = 0) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).locale(locale))
    }

    public static func integer(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    /// Ungrouped, round-trippable values for editable calibration fields.
    public static func editableDecimal(_ value: Double) -> String {
        String(value).replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    public static func decimalInput(_ input: String) -> Double? {
        let digits = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(digits), value.isFinite else { return nil }
        return value
    }

    public static func plural(_ count: Int, one: String, other: String) -> String {
        count == 1 ? text(one) : format(other, count)
    }

    public static func error(_ error: any Error) -> String {
        if error is CancellationError { return text("Operation cancelled") }
        if let localized = error as? any LocalizedError, let description = localized.errorDescription {
            return description
        }
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain {
            switch value.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return text("The file was not found.")
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return text("Access to the file was denied.")
            case NSFileWriteOutOfSpaceError: return text("There is not enough free storage.")
            case NSUserCancelledError: return text("Operation cancelled")
            case 256..<512: return text("The file could not be read.")
            case 512..<1024: return text("The file could not be saved.")
            default: break
            }
        }
        if value.domain == NSPOSIXErrorDomain { return systemError(Int32(clamping: value.code)) }
        return format("Operation failed (%@ / %d).", value.domain, value.code)
    }

    public static func systemError(_ code: Int32) -> String {
        switch code {
        case EACCES, EPERM: text("Permission denied")
        case ECONNREFUSED: text("Connection refused")
        case ETIMEDOUT: text("Connection timed out")
        case ENETDOWN, ENETUNREACH, EHOSTUNREACH: text("Network unavailable")
        case ENODEV, ENXIO, ENOENT: text("Device unavailable")
        case ECANCELED: text("Operation cancelled")
        case EBUSY: text("Resource busy")
        case EIO: text("I/O error")
        default: format("System error %d", code)
        }
    }

    public static func date(_ value: Date, dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
                            timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        value.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle).locale(locale))
    }
}

/// Keeps asynchronous UI messages semantic so changing language also updates
/// messages that were produced before the switch.
public enum LocalizedMessage: ExpressibleByStringLiteral, Sendable {
    case key(String)
    case formatted(String, [String])
    case failure(any Error)
    case wrappedError(String, any Error)

    public init(stringLiteral value: String) { self = .key(value) }

    public var text: String {
        switch self {
        case .key(let key): L10n.text(key)
        case .formatted(let key, let arguments):
            String(format: L10n.text(key), locale: L10n.locale, arguments: arguments)
        case .failure(let error): L10n.error(error)
        case .wrappedError(let key, let error): L10n.format(key, L10n.error(error))
        }
    }
}
