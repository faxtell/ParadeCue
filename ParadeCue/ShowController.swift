import Foundation
import AVFoundation
import SwiftUI

enum Cue: String, CaseIterable, Identifiable, Codable {
    case opening, moving, stop, show, restart, finale
    var id: String { rawValue }
    var title: String {
        switch self {
        case .opening: return "オープニング"
        case .moving: return "移動ループ"
        case .stop: return "停止演出"
        case .show: return "停止中のショー"
        case .restart: return "再開演出"
        case .finale: return "フィナーレ"
        }
    }
    var required: Bool { self == .moving }
    var icon: String {
        switch self {
        case .opening: return "sparkles"
        case .moving: return "repeat"
        case .stop: return "pause.circle"
        case .show: return "music.note"
        case .restart: return "arrow.clockwise"
        case .finale: return "flag.checkered"
        }
    }
}

struct StoredCue: Codable {
    let file: String
    let name: String
    let seconds: Double
}

enum CueError: LocalizedError {
    case invalid, tooLong, totalTooLong, missing, conversion
    var errorDescription: String? {
        switch self {
        case .invalid: return "音源を読み込めませんでした。DRMのない音声ファイルを選択してください。"
        case .tooLong: return "1つの音源は5分以内にしてください。"
        case .totalTooLong: return "登録音源の合計は10分以内にしてください。"
        case .missing: return "移動曲を登録してください。"
        case .conversion: return "音声の変換に失敗しました。WAVまたはAACをお試しください。"
        }
    }
}

@MainActor
final class ShowController: ObservableObject {
    enum Mode: Equatable {
        case idle, opening, moving, stopping, show, restarting, finishing
        var title: String {
            switch self {
            case .idle: return "STANDBY"
            case .opening: return "OPENING"
            case .moving: return "MOVING LOOP"
            case .stopping: return "STOP CUE"
            case .show: return "SHOW MODE"
            case .restarting: return "RESTART CUE"
            case .finishing: return "FINALE"
            }
        }
    }
    @Published private(set) var mode: Mode = .idle
    @Published private(set) var pending: String? = nil
    @Published private(set) var library: [Cue: StoredCue] = [:]
    @Published var error: String? = nil
    @Published var boundary = true { didSet { UserDefaults.standard.set(boundary, forKey: "boundary") } }
    @Published var autoReturn = false { didSet { UserDefaults.standard.set(autoReturn, forKey: "autoReturn") } }
    @Published var volume: Double = 1 { didSet { player.volume = Float(volume) } }
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    private var buffers: [Cue: AVAudioPCMBuffer] = [:]
    private var generation = UUID()
    private var observers: [NSObjectProtocol] = []
    private var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ParadeCueAudio", isDirectory: true)
    }
    var ready: Bool { library[.moving] != nil }
    var canEdit: Bool { mode == .idle }
    var canShow: Bool { mode == .moving && pending == nil }
    var effectiveAutoReturn: Bool { autoReturn && library[.show] != nil }
    var canResume: Bool { mode == .show && pending == nil && !effectiveAutoReturn }
    var canFinish: Bool { (mode == .moving || mode == .show) && pending == nil && !(mode == .show && effectiveAutoReturn) }

    init() {
        if let data = UserDefaults.standard.data(forKey: "cueLibrary"),
           let saved = try? JSONDecoder().decode([Cue: StoredCue].self, from: data) {
            library = saved.filter { FileManager.default.fileExists(atPath: root.appendingPathComponent($0.value.file).path) }
        }
        boundary = UserDefaults.standard.object(forKey: "boundary") as? Bool ?? true
        autoReturn = UserDefaults.standard.bool(forKey: "autoReturn")
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let kind = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if kind == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in self?.reset() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.reset() }
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if let self, self.mode != .idle, !self.engine.isRunning { self.reset() }
            }
        })
    }

    private func save() {
        if let data = try? JSONEncoder().encode(library) { UserDefaults.standard.set(data, forKey: "cueLibrary") }
    }
    func add(_ cue: Cue, from source: URL) throws {
        guard canEdit else { return }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let fileName = UUID().uuidString + "." + (source.pathExtension.isEmpty ? "wav" : source.pathExtension)
        let dest = root.appendingPathComponent(fileName)
        do {
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
                do { try fm.copyItem(at: readableURL, to: dest) }
                catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            let file = try AVAudioFile(forReading: dest)
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            guard seconds.isFinite, seconds > 0 else { throw CueError.invalid }
            guard seconds <= 300 else { throw CueError.tooLong }
            let others = library.filter { $0.key != cue }.values.reduce(0.0) { $0 + $1.seconds }
            guard others + seconds <= 600 else { throw CueError.totalTooLong }
            _ = try decode(dest)
            if let old = library[cue] { try? fm.removeItem(at: root.appendingPathComponent(old.file)) }
            library[cue] = StoredCue(file: fileName, name: source.lastPathComponent, seconds: seconds)
            save()
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
    }
    func remove(_ cue: Cue) {
        guard canEdit, let old = library.removeValue(forKey: cue) else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(old.file))
        save()
    }

    private func decode(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let seconds = Double(file.length) / sourceFormat.sampleRate
        guard file.length > 0, seconds.isFinite, seconds <= 300, file.length <= Int64(UInt32.max) else { throw CueError.invalid }
        guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw CueError.invalid }
        try file.read(into: input)
        if sourceFormat.isEqual(format) { return input }
        guard let converter = AVAudioConverter(from: sourceFormat, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ceil(Double(input.frameLength) * format.sampleRate / sourceFormat.sampleRate) + 4096)) else { throw CueError.conversion }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if supplied { state.pointee = .endOfStream; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, conversionError == nil, output.frameLength > 0 else { throw conversionError ?? CueError.conversion as NSError }
        return output
    }

    func start() {
        guard mode == .idle, ready else { return }
        do {
            buffers = [:]
            for (cue, item) in library { buffers[cue] = try decode(root.appendingPathComponent(item.file)) }
            guard buffers[.moving] != nil else { throw CueError.missing }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            generation = UUID()
            if let opening = buffers[.opening] {
                mode = .opening
                enqueue(opening) { [weak self] in self?.mode = .moving }
            } else { mode = .moving }
            loop(.moving)
            player.play()
        } catch { reset(); self.error = error.localizedDescription }
    }

    private func beginTransition(_ label: String, to next: Mode, action: () -> Void) {
        let waitForLoop = boundary && (mode == .moving || (mode == .show && buffers[.show] != nil))
        generation = UUID()
        pending = label
        guard let marker = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else { reset(); return }
        marker.frameLength = 1
        if let channels = marker.floatChannelData { for channel in 0..<Int(format.channelCount) { channels[channel][0] = 0 } }
        if !waitForLoop { player.stop() }
        enqueue(marker, options: waitForLoop ? [.interruptsAtLoop] : []) { [weak self] in
            self?.pending = nil
            self?.mode = next
        }
        action()
        if !waitForLoop { player.play() }
    }
    private func enqueue(_ buffer: AVAudioPCMBuffer, options: AVAudioPlayerNodeBufferOptions = [], after: (() -> Void)? = nil) {
        let token = generation
        player.scheduleBuffer(buffer, at: nil, options: options, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let after else { return }
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                after()
            }
        }
    }
    private func loop(_ cue: Cue) {
        if let b = buffers[cue] { enqueue(b, options: [.loops]) }
    }
    private func queueCue(_ cue: Cue, after: (() -> Void)? = nil) {
        if let b = buffers[cue] { enqueue(b, after: after) }
        else { after?() }
    }
    func show() {
        guard canShow else { return }
        let hasStop = buffers[.stop] != nil
        beginTransition("停止演出を予約", to: hasStop ? .stopping : .show) {
            if hasStop { queueCue(.stop) { [weak self] in self?.mode = .show } }
            if effectiveAutoReturn {
                if let show = buffers[.show] {
                    enqueue(show) { [weak self] in
                        guard let self else { return }
                        self.mode = self.buffers[.restart] == nil ? .moving : .restarting
                    }
                }
                if buffers[.restart] != nil { queueCue(.restart) { [weak self] in self?.mode = .moving } }
                loop(.moving)
            } else { loop(.show) }
        }
    }
    func resume() {
        guard canResume else { return }
        let hasRestart = buffers[.restart] != nil
        beginTransition("移動再開を予約", to: hasRestart ? .restarting : .moving) {
            if hasRestart { queueCue(.restart) { [weak self] in self?.mode = .moving } }
            loop(.moving)
        }
    }
    func finish() {
        guard canFinish else { return }
        beginTransition("フィナーレを予約", to: .finishing) {
            if let end = buffers[.finale] { enqueue(end) { [weak self] in self?.reset() } }
            else {
                let end = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
                end.frameLength = 1
                if let channels = end.floatChannelData { for i in 0..<Int(format.channelCount) { channels[i][0] = 0 } }
                enqueue(end) { [weak self] in self?.reset() }
            }
        }
    }
    func reset() {
        generation = UUID()
        player.stop()
        engine.stop()
        buffers.removeAll()
        pending = nil
        mode = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
