import AppKit
import SwiftUI
import SmartStickyCore

struct SettingsView: View {
    @ObservedObject var store: NoteStore

    @State private var provider: AIProviderPreset = .deepSeek
    @State private var apiKey = ""
    @State private var customBaseURL = ""
    @State private var customModel = ""
    @State private var showAdvanced = false
    @State private var hasLoaded = false
    @State private var saveMessage: String?
    @State private var saveError: String?
    @State private var statusText = "尚未配置（不影响写便签）"
    @State private var statusIsGood = false
    @State private var hasStoredKey = false
    @State private var legacyNotice: String?

    private var activeBaseURL: String {
        provider == .custom ? customBaseURL : provider.baseURL
    }

    private var activeModel: String {
        provider == .custom ? customModel : provider.model
    }

    var body: some View {
        Form {
            Section("AI 助手（可选）") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("平时写便签、引用数字完全不需要 AI。只有想让它帮忙把一句话变成可复算公式时，才需要在这里配置。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    LabeledContent("服务商") {
                        Picker("服务商", selection: $provider) {
                            ForEach(AIProviderPreset.allCases, id: \.self) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 240, alignment: .trailing)
                    }

                    if provider == .custom {
                        Text("适用于任何兼容 Chat Completions 的服务。Base URL 通常以 /v1 结尾。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        LabeledContent("接口地址") {
                            TextField("", text: $customBaseURL, prompt: Text("https://api.example.com/v1"))
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("模型名") {
                            TextField("", text: $customModel, prompt: Text("模型提供方给出的名称"))
                                .textFieldStyle(.roundedBorder)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.green.opacity(0.85))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    hasStoredKey
                                        ? "接口地址和模型已经选好，API Key 已保存在钥匙串。"
                                        : "接口地址和模型已经替你填好，只差一个 API Key。"
                                )
                                    .font(.callout.weight(.medium))
                                Text("\(provider.shortTitle) · \(provider.model)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let url = provider.keyPageURL {
                            Link("去 \(provider.shortTitle) 获取 API Key ↗", destination: url)
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("API Key")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        SecureField(
                            hasStoredKey ? "已保存在钥匙串；如需更换再粘贴" : "在这里粘贴 API Key",
                            text: $apiKey
                        )
                            .textFieldStyle(.roundedBorder)
                        Button("粘贴") {
                            pasteKeyFromClipboard()
                        }
                        .controlSize(.regular)
                    }
                }
                .padding(.vertical, 2)

                HStack(spacing: 10) {
                    Button("保存并启用") {
                        saveAISettings()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("清除 AI 配置") {
                        clearAISettings()
                    }
                    Spacer()
                    Text(statusText)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(statusIsGood ? Color.green : Color.secondary)
                }

                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(PaperTheme.errorInk)
                }
                if let saveMessage {
                    Label(saveMessage, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let legacyNotice {
                    Label(legacyNotice, systemImage: "wrench.and.screwdriver")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("怎么填？")
                        .font(.footnote.weight(.semibold))
                    Text(
                        hasStoredKey
                            ? "现在不需要再填，可以直接用。以后想换 Key：点上面的链接创建一个新 Key，回到这里粘贴并保存即可。"
                            : "① 点上面的链接打开服务商网站，登录并创建一个 API Key。\n② 回到这里点“粘贴”，再点“保存并启用”。"
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)

                if provider != .custom {
                    DisclosureGroup("高级设置（一般不用改）", isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("接口地址：\(provider.baseURL)")
                            Text("模型：\(provider.model)")
                            Text("换服务商时，在上面的“服务商”菜单里切换即可。")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                    }
                }

                Text("Key 只保存在这台 Mac 的钥匙串中，不写进便签、日志或状态文件。AI 只生成公式，最终数字仍由本地计算引擎算出。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("快捷键") {
                LabeledContent("新建便签", value: "⌥⌘N")
                LabeledContent("从剪贴板新建表格便签", value: "⌥⌘E")
                Text("第一版固定使用这两个快捷键；按下后，新便签出现在鼠标附近。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("运行方式") {
                Text("只在菜单栏常驻，不显示 Dock 图标。便签只保存在本机，不登录、不联网、不同步。关闭一张便签即撕掉它；30 秒内可从菜单栏撤销。当前活跃便签：\(store.state.notes.count) 张。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 660)
        .onAppear {
            guard !hasLoaded else { return }
            loadSettings()
            hasLoaded = true
        }
        .onChange(of: provider) { _, newValue in
            saveMessage = nil
            saveError = nil
            if newValue == .custom {
                showAdvanced = true
            }
        }
    }

    private func loadSettings() {
        let migrated = AIConfiguration.migrateLegacyMisconfigurationIfNeeded()
        let shouldShowMigrationNotice = migrated
            || UserDefaults.standard.bool(forKey: AIConfiguration.legacyMigrationNoticeDefaultsKey)
        let loaded = AIConfiguration.loadWithoutReadingKey()
        hasStoredKey = !loaded.apiKey.isEmpty
        apiKey = ""
        legacyNotice = shouldShowMigrationNotice
            ? "检测到之前填的是 DeepSeek 网页地址，已自动切换为官方 API 接口和模型；你保存的 Key 没有动，不用重新输入。"
            : nil
        if shouldShowMigrationNotice {
            UserDefaults.standard.removeObject(forKey: AIConfiguration.legacyMigrationNoticeDefaultsKey)
        }
        if loaded.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           loaded.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            provider = .deepSeek
        } else {
            let detected = AIProviderPreset.detect(baseURL: loaded.baseURL)
            if detected == .custom {
                provider = .custom
                customBaseURL = loaded.baseURL
                customModel = loaded.model
            } else {
                provider = detected
                showAdvanced = false
            }
        }
        if hasStoredKey, shouldShowMigrationNotice {
            statusIsGood = true
            statusText = "Key 已保留，配置已纠正"
        } else if hasStoredKey, provider != .custom {
            statusIsGood = true
            statusText = "Key 已在钥匙串，可以使用"
        } else if hasStoredKey {
            statusIsGood = false
            statusText = "Key 已保存；请检查接口地址和模型"
        } else {
            statusIsGood = false
            statusText = "尚未配置（不影响写便签）"
        }
    }

    private func pasteKeyFromClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            saveError = "剪贴板里没有文字。"
            saveMessage = nil
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            saveError = "剪贴板里没有可用的 API Key。"
            saveMessage = nil
            return
        }
        apiKey = trimmed
        saveError = nil
        saveMessage = "已粘贴。再点“保存并启用”。"
    }

    private func saveAISettings() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = activeBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty || hasStoredKey else {
            saveError = "还差 API Key：请先在上面的输入框粘贴，或点“粘贴”。"
            saveMessage = nil
            return
        }
        guard provider != .custom || (!base.isEmpty && !model.isEmpty) else {
            saveError = "自定义服务还需要填写“接口地址”和“模型名”。"
            saveMessage = nil
            return
        }
        let configuration = AIConfiguration(
            baseURL: base,
            model: model,
            apiKey: key.isEmpty ? "stored-in-keychain" : key
        )
        guard configuration.isConfigured else {
            saveError = "接口地址需要以 http:// 或 https:// 开头；请检查后再保存。"
            saveMessage = nil
            return
        }
        do {
            let saved = AIConfiguration(baseURL: base, model: model, apiKey: key)
            let stillHasKey = try saved.save(preserveExistingKeyIfEmpty: true)
            hasStoredKey = stillHasKey
            apiKey = ""
            saveError = nil
            legacyNotice = nil
            saveMessage = key.isEmpty
                ? "已保存，继续使用钥匙串里原来的 Key。"
                : "已保存，API Key 已存入钥匙串。"
            statusText = "已配置，可以使用"
            statusIsGood = stillHasKey
        } catch {
            saveMessage = nil
            saveError = error.localizedDescription
        }
    }

    private func clearAISettings() {
        do {
            _ = try AIConfiguration().save(preserveExistingKeyIfEmpty: false)
            apiKey = ""
            hasStoredKey = false
            legacyNotice = nil
            saveError = nil
            saveMessage = "已清除 AI 配置。写便签、拖数字和原来的公式都不受影响。"
            statusText = "尚未配置（不影响写便签）"
            statusIsGood = false
        } catch {
            saveMessage = nil
            saveError = error.localizedDescription
        }
    }
}
