import Foundation
import Combine

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case en
    case fr
}

@MainActor
public final class L10n: ObservableObject {
    public static let shared = L10n()

    @Published public private(set) var language: AppLanguage = .system
    @Published public private(set) var effectiveCode: String = "en"

    private var tables: [String: [String: String]] = [:]

    public init(customLocalesDirectory: URL? = nil) {
        loadTables(customDirectory: customLocalesDirectory)
        applyLanguage(.system)
    }

    public func setLanguage(_ lang: AppLanguage) {
        applyLanguage(lang)
    }

    public func allKeys(for code: String) -> Set<String> {
        Set(tables[code]?.keys ?? Dictionary<String, String>().keys)
    }

    public func rawValue(for key: String, code: String) -> String? {
        tables[code]?[key]
    }

    private func applyLanguage(_ lang: AppLanguage) {
        self.language = lang
        switch lang {
        case .fr:
            self.effectiveCode = "fr"
        case .en:
            self.effectiveCode = "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            self.effectiveCode = preferred.lowercased().hasPrefix("fr") ? "fr" : "en"
        }
        objectWillChange.send()
    }

    public func t(_ key: String, _ params: [String: String] = [:]) -> String {
        let raw = tables[effectiveCode]?[key]
            ?? tables["en"]?[key]
            ?? tables["fr"]?[key]
            ?? key
        guard !params.isEmpty else { return raw }
        var result = raw
        for (k, v) in params {
            result = result.replacingOccurrences(of: "{\(k)}", with: v)
        }
        return result
    }

    public var currentLocale: Locale {
        Locale(identifier: effectiveCode == "fr" ? "fr_FR" : "en_US")
    }

    public func formatInteger(_ value: Int) -> String {
        let fmt = NumberFormatter()
        fmt.locale = currentLocale
        fmt.numberStyle = .decimal
        return fmt.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public func formatMB(_ bytes: UInt64) -> String {
        let mib = max(1, Int((Double(bytes) / 1_048_576.0).rounded()))
        return "\(formatInteger(mib)) \(t("unit.mb"))"
    }

    private func loadTables(customDirectory: URL?) {
        let candidates = candidateLocaleDirectories(customDirectory: customDirectory)
        for code in ["fr", "en"] {
            for dir in candidates {
                let fileURL = dir.appendingPathComponent("\(code).json")
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let data = try? Data(contentsOf: fileURL),
                   let dict = try? JSONDecoder().decode([String: String].self, from: data) {
                    tables[code] = dict
                    break
                }
            }
        }
    }

    private func candidateLocaleDirectories(customDirectory: URL?) -> [URL] {
        var dirs: [URL] = []
        if let customDirectory {
            dirs.append(customDirectory)
        }
        if let resURL = Bundle.main.resourceURL {
            dirs.append(resURL.appendingPathComponent("locales"))
        }
        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        dirs.append(execDir.appendingPathComponent("locales"))
        dirs.append(execDir.appendingPathComponent("../Resources/locales").standardized)
        dirs.append(execDir.appendingPathComponent("../../locales").standardized)
        dirs.append(execDir.appendingPathComponent("../../../locales").standardized)

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        dirs.append(cwd.appendingPathComponent("locales"))

        let sourceFile = URL(fileURLWithPath: #filePath)
        let projectRoot = sourceFile
            .deletingLastPathComponent() // Localization
            .deletingLastPathComponent() // TuckBarCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // TuckBar root
        dirs.append(projectRoot.appendingPathComponent("locales"))

        return dirs
    }
}
