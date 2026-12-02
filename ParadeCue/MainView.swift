import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MainView: View {
    @ObservedObject var controller: ShowController
    @State private var selectedCue: Cue = .moving
    @State private var importing = false
    @State private var tab = 0
    @State private var confirmReset = false
    private let accent = Color(red: 0.37, green: 0.89, blue: 0.72)

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { controlPage.navigationTitle("Parade Cue") }
                .tabItem { Label("コントロール", systemImage: "slider.horizontal.3") }.tag(0)
            NavigationStack { libraryPage.navigationTitle("音源ライブラリ") }
                .tabItem { Label("音源", systemImage: "music.note.list") }.tag(1)
            NavigationStack { settingsPage.navigationTitle("設定") }
                .tabItem { Label("設定", systemImage: "gearshape") }.tag(2)
        }
        .tint(accent)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            do { if let url = try result.get().first { try controller.add(selectedCue, from: url) } }
            catch { controller.error = error.localizedDescription }
        }
        .alert("エラー", isPresented: Binding(get: { controller.error != nil }, set: { if !$0 { controller.error = nil } })) {
            Button("OK") { controller.error = nil }
        } message: { Text(controller.error ?? "") }
        .alert("再生を緊急停止しますか？", isPresented: $confirmReset) {
            Button("緊急停止", role: .destructive) { controller.reset() }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("予約済みの演出もキャンセルし、待機状態に戻ります。") }
    }

    private var controlPage: some View {
        ScrollView {
            VStack(spacing: 18) {
                statusCard
                if !controller.ready { setupButton }
                cueButtons
                volumeControl
                emergencyButton
            }.padding(16)
        }.background(Color.black.opacity(0.2))
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusHeader
            Text(controller.mode.title)
                .font(.system(size: 32, weight: .heavy, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(modeColor)
            statusBars
            if let pending = controller.pending {
                Label(pending + (controller.boundary ? " • ループ終端で切替" : ""), systemImage: "clock.badge.checkmark")
                    .font(.footnote.weight(.medium)).foregroundStyle(.orange)
            } else {
                Text(statusText).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.white.opacity(0.09)))
    }

    private var statusHeader: some View {
        HStack {
            Circle().fill(controller.mode == .idle ? Color.gray : accent).frame(width: 9, height: 9)
            Text("LIVE CONTROL").font(.caption.weight(.semibold)).tracking(2).foregroundStyle(.secondary)
            Spacer()
            Text(controller.boundary ? "LOOP SYNC" : "IMMEDIATE")
                .font(.caption2.monospaced().weight(.bold)).foregroundStyle(accent)
        }
    }

    private var statusBars: some View {
        HStack(spacing: 4) {
            ForEach(0..<42) { index in
                statusBar(index)
            }
        }.frame(height: 48).accessibilityHidden(true)
    }

    private func statusBar(_ index: Int) -> some View {
        let height: CGFloat = controller.mode == .idle ? 5 : CGFloat(8 + (index * 17 % 35))
        let color: Color = modeColor.opacity(controller.mode == .idle ? 0.24 : 0.8)
        return Capsule().fill(color)
            .frame(maxWidth: .infinity)
            .frame(height: height)
    }

    private var setupButton: some View {
        Button { tab = 1 } label: {
            HStack {
                Image(systemName: "music.note.list")
                Text("まず移動曲とショー曲を登録")
                Spacer()
                Image(systemName: "chevron.right")
            }
            .font(.subheadline.weight(.semibold))
            .padding(15)
            .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).foregroundStyle(accent)
    }

    private var cueButtons: some View {
        VStack(spacing: 12) {
            controlButton("パレード開始", subtitle: "オープニング → 移動ループ", icon: "play.fill", color: accent,
                          enabled: controller.ready && controller.mode == .idle, action: controller.start)
            HStack(spacing: 12) {
                controlButton("停止・ショー", subtitle: "STOP CUE", icon: "pause.fill", color: .orange,
                              enabled: controller.canShow, action: controller.show)
                controlButton("移動再開", subtitle: "RESTART", icon: "repeat", color: .cyan,
                              enabled: controller.canResume, action: controller.resume)
            }
            controlButton("フィナーレ", subtitle: "終了演出へ", icon: "flag.checkered", color: .purple,
                          enabled: controller.canFinish, action: controller.finish)
        }
    }

    private var volumeControl: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary)
            Slider(value: $controller.volume, in: 0...1).accessibilityLabel("再生音量")
            Text("\(Int(controller.volume * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.padding(.vertical, 8)
    }

    private var emergencyButton: some View {
        Button(role: .destructive) { confirmReset = true } label: {
            Label("緊急停止", systemImage: "stop.fill")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(12)
        }.buttonStyle(.bordered).tint(.red).disabled(controller.mode == .idle)
    }

    private var modeColor: Color {
        switch controller.mode {
        case .idle: return .gray
        case .moving, .opening: return accent
        case .show, .stopping: return .orange
        case .restarting: return .cyan
        case .finishing: return .purple
        }
    }
    private var statusText: String {
        switch controller.mode {
        case .idle: return controller.ready ? "準備完了 • 開始を押してください" : "音源の登録を待っています"
        case .opening: return "オープニング再生中"
        case .moving: return "移動音楽をループ再生中"
        case .stopping: return "停止演出を再生中"
        case .show: return controller.autoReturn ? "ショー終了後、自動的に移動再開" : "ショー音楽をループ再生中"
        case .restarting: return "移動再開の演出中"
        case .finishing: return "フィナーレ再生中"
        }
    }
    private func controlButton(_ title: String, subtitle: String, icon: String, color: Color, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 23, weight: .semibold))
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text(subtitle).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .foregroundStyle(enabled ? color : Color.secondary)
                .background((enabled ? color : Color.gray).opacity(enabled ? 0.13 : 0.07), in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private var libraryPage: some View {
        List {
            Section {
                ForEach(Cue.allCases) { cue in
                    HStack(spacing: 12) {
                        Image(systemName: cue.icon).font(.title3).foregroundStyle(accent).frame(width: 26)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(cue.title).font(.headline)
                            if let item = controller.library[cue] {
                                Text(item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(String(format: "%d:%02d", Int(item.seconds) / 60, Int(item.seconds) % 60))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            } else { Text(cue.required ? "必須 • 未登録" : "任意 • 未登録").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button { selectedCue = cue; importing = true } label: { Image(systemName: controller.library[cue] == nil ? "plus.circle.fill" : "arrow.triangle.2.circlepath") }
                            .buttonStyle(.borderless).accessibilityLabel(cue.title + "を登録")
                        if controller.library[cue] != nil {
                            Button(role: .destructive) { controller.remove(cue) } label: { Image(systemName: "trash").foregroundStyle(.red) }
                                .buttonStyle(.borderless).accessibilityLabel(cue.title + "を削除")
                        }
                    }.padding(.vertical, 5).disabled(!controller.canEdit)
                }
            } header: { Text("再生順序") } footer: {
                Text("移動曲とショー曲の2曲が必須です。その他は任意。DRMのないWAV、M4A、MP3などに対応します。1曲5分・合計10分まで。編集は待機中のみ可能です。")
            }
        }
    }
    private var settingsPage: some View {
        Form {
            Section("切り替え") {
                Toggle("ループ終端で切り替え", isOn: $controller.boundary)
                Toggle("ショー終了後に自動再開", isOn: $controller.autoReturn)
            }.disabled(!controller.canEdit)
            Section("使い方") {
                Text("移動曲を再生中に停止・ショーを押すと、停止演出を経てショー曲に切り替わります。自動再開がオフの場合は、移動再開を押すまでショー曲をループします。")
                Text("ループ終端モードでは、音源全体の終わりまで待ちます。短いループ専用音源を使うと、待ち時間を短くできます。")
                Text("画面ロック中も再生できます。通話などによる割り込みや出力機器の切断時は、安全のため再生を停止します。")
            }
            Section("アプリについて") { LabeledContent("バージョン", value: "0.1.0") }
        }
    }
}
