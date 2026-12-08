import SwiftUI
import VeloCore

struct LanguagePicker: View {
    @AppStorage(L10n.preferenceKey) private var preference = VeloLanguage.system

    var body: some View {
        Picker(L10n.text("language.title"), selection: $preference) {
            Text(L10n.text("language.system")).tag(VeloLanguage.system)
            Text(verbatim: "English").tag(VeloLanguage.english)
            Text(verbatim: "简体中文").tag(VeloLanguage.simplifiedChinese)
        }
    }
}
