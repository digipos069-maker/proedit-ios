import SwiftUI
import UIKit

/// Me > AI Assistant: pick Gemini, OpenAI or Claude, paste your own key, pick a model, test it.
struct AISettingsView: View {
    var onClose: (() -> Void)?

    @State private var engine: AIEngine = AISettings.engine
    @State private var captions = AISettings.captionsFromSpeech
    @State private var provider: AIProviderKind = AISettings.provider
    @State private var key = ""
    @State private var hasKey = false
    @State private var model = ""
    @State private var models: [String] = []
    @State private var testing = false
    @State private var status: (ok: Bool, text: String)?
    @State private var showKey = false
    @FocusState private var keyFocused: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("AI Assistant").font(.system(size: 19, weight: .bold)).foregroundStyle(Pro.homeText)
                Spacer()
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .buttonStyle(.proIcon(size: 36, fill: Pro.panelRaised))
                        .accessibilityLabel("Close")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Who plans the auto edit") {
                        ChoiceRow {
                            ForEach(AIEngine.allCases) { e in
                                Choice(label: e.label, selected: e == engine) {
                                    engine = e
                                    AISettings.engine = e
                                }
                            }
                        }
                        Text(engine == .proedit
                             ? (ProEditCloud.isConfigured
                                ? "ProEdit AI is built in. No key needed. Your phone checks your clips first and only small frames and the shot list are sent."
                                : "ProEdit AI isn't switched on in this version yet. Choose \"My own AI key\" for now.")
                             : "Advanced: use your own Gemini, OpenAI or Claude account. Your key stays on this phone in the Keychain, and that company bills your account (usually a few cents per auto edit).")
                            .font(.system(size: 13)).foregroundStyle(Pro.dim)
                    }

                    Toggle(isOn: $captions) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Captions from speech").font(.system(size: 14, weight: .semibold)).foregroundStyle(Pro.homeText)
                            Text("Turns what people say into animated captions, using Apple speech recognition (on the phone when it can).")
                                .font(.system(size: 12)).foregroundStyle(Pro.dim)
                        }
                    }
                    .tint(Pro.green)
                    .onChange(of: captions) { AISettings.captionsFromSpeech = $0 }

                    if engine == .ownKey {

                    section("AI") {
                        ChoiceRow {
                            ForEach(AIProviderKind.allCases) { p in
                                Choice(label: p.shortLabel, selected: p == provider) { switchTo(p) }
                            }
                        }
                    }

                    section("API key") {
                        HStack(spacing: 8) {
                            Group {
                                if showKey {
                                    TextField(hasKey ? "Saved. Paste a new key to replace it" : "Paste your \(provider.shortLabel) API key", text: $key)
                                } else {
                                    SecureField(hasKey ? "Saved. Paste a new key to replace it" : "Paste your \(provider.shortLabel) API key", text: $key)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($keyFocused)
                            .font(.system(size: 15, design: .monospaced))
                            Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                                .buttonStyle(.proIcon(size: 32))
                                .accessibilityLabel(showKey ? "Hide key" : "Show key")
                        }
                        .padding(.leading, 10)
                        .frame(height: 44)
                        .background(Pro.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(keyFocused ? Pro.yellow : .clear, lineWidth: 1.5))

                        HStack(spacing: 8) {
                            Button("Paste") {
                                if let s = UIPasteboard.general.string { key = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                            .buttonStyle(.pro(.secondary, size: .small))
                            Button(provider.keyHint) { openURL(provider.keyURL) }
                                .buttonStyle(.pro(.outline, size: .small))
                            Spacer()
                            if hasKey {
                                Button("Remove") { removeKey() }.buttonStyle(.pro(.danger, size: .small))
                            }
                        }
                    }

                    section("Model") {
                        if models.isEmpty {
                            TextField(provider.defaultModel, text: $model)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15, design: .monospaced))
                                .padding(.horizontal, 10)
                                .frame(height: 40)
                                .background(Pro.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                            Text("Test connection loads the models your key can use.")
                                .font(.system(size: 12)).foregroundStyle(Pro.dim)
                        } else {
                            Menu {
                                ForEach(models, id: \.self) { m in
                                    Button(m) { model = m; AISettings.setModel(m, for: provider) }
                                }
                            } label: {
                                HStack {
                                    Text(model).font(.system(size: 15, design: .monospaced)).foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: "chevron.up.chevron.down").foregroundStyle(Pro.dim)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 40)
                                .background(Pro.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }

                    Button {
                        Task { await saveAndTest() }
                    } label: {
                        HStack(spacing: 8) {
                            if testing { ProgressView().tint(.white) }
                            Text(testing ? "Testing..." : "Save and test connection")
                        }
                    }
                    .buttonStyle(.pro(.primary, size: .large, fill: true))
                    .disabled(testing || (key.isEmpty && !hasKey))

                    if let status {
                        Label(status.text, systemImage: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(status.ok ? Pro.green : Pro.coral)
                    }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
            }
        }
        .background(Pro.black.ignoresSafeArea())
        .onAppear { load(provider) }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Pro.homeText)
            content()
        }
    }

    private func load(_ p: AIProviderKind) {
        hasKey = AIKeychain.key(for: p) != nil
        key = ""
        model = AISettings.model(for: p)
        models = []
        status = nil
    }

    private func switchTo(_ p: AIProviderKind) {
        provider = p
        AISettings.provider = p
        load(p)
    }

    private func removeKey() {
        AIKeychain.setKey(nil, for: provider)
        load(provider)
        status = (true, "Key removed from this phone.")
    }

    private func saveAndTest() async {
        keyFocused = false
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let useKey = typed.isEmpty ? AIKeychain.key(for: provider) : typed else { return }
        let chosen = model.trimmingCharacters(in: .whitespacesAndNewlines)
        testing = true
        status = nil
        defer { testing = false }
        do {
            let list = try await provider.makeClient(apiKey: useKey, model: chosen).listModels()
            // The key works: keep it.
            if !typed.isEmpty {
                guard AIKeychain.setKey(typed, for: provider) else {
                    status = (false, "Could not save the key in the Keychain.")
                    return
                }
                key = ""
                hasKey = true
            }
            AISettings.provider = provider
            models = list
            var final = chosen.isEmpty ? provider.defaultModel : chosen
            if !list.isEmpty && !list.contains(final) { final = provider.bestModel(from: list) ?? final }
            model = final
            AISettings.setModel(final, for: provider)
            status = (true, "Connected to \(provider.shortLabel). Using \(final).")
        } catch {
            status = (false, error.localizedDescription)
        }
    }
}
