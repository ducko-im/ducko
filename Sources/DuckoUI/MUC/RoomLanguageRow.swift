import DuckoCore
import Foundation
import SwiftUI

/// The room's language as a pop-up of language names, keeping a language tag Ducko does not list as its own entry.
struct RoomLanguageRow: View {
    private struct Language {
        let code: String
        let name: String
    }

    /// The two-letter ISO 639-1 languages, named in the user's language and sorted by that name.
    private static let languages: [Language] = Locale.LanguageCode.isoLanguageCodes
        .map(\.identifier)
        .filter { $0.count == 2 }
        .compactMap { code in Locale.current.localizedString(forLanguageCode: code).map { Language(code: code, name: $0) } }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    @Binding var form: DataFormInfo

    var body: some View {
        if let field = form.field(.lang) {
            let selection = $form.singleValue(for: field.id)
            Picker(RoomConfigOption.lang.label, selection: selection) {
                Text("None").tag("")
                if let unlisted = unlistedLanguage(selection.wrappedValue) {
                    Text(unlisted.name).tag(unlisted.code)
                }
                Divider()
                ForEach(Self.languages, id: \.code) { language in
                    Text(language.name).tag(language.code)
                }
            }
            .accessibilityIdentifier("room-settings-language")
        }
    }

    /// The room's current language when the list does not hold it, such as a tag with a region.
    private func unlistedLanguage(_ code: String) -> Language? {
        guard !code.isEmpty, !Self.languages.contains(where: { $0.code == code }) else { return nil }
        return Language(code: code, name: Locale.current.localizedString(forIdentifier: code) ?? code)
    }
}
