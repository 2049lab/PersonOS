import AVFoundation
import Speech
import SwiftUI

/// Dictation only fills the draft. No audio file, network fallback or automatic send.
@MainActor
final class PicoDictation: ObservableObject {
  @Published private(set) var active = false
  private var engine: AVAudioEngine?
  private var task: SFSpeechRecognitionTask?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var generation = UUID()
  private var timeout: Task<Void, Never>?

  func start(update: @escaping (String) -> Void, fail: @escaping (String) -> Void) {
    guard !active else { return }
    let stamp = UUID()
    generation = stamp
    active = true
    Task { [self] in
      guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
        recognizer.supportsOnDeviceRecognition
      else {
        stop()
        fail("这台 Mac 暂时不支持本机中文语音识别。可以直接输入文字。")
        return
      }
      let status = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
      guard generation == stamp else { return }
      guard status == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else {
        if generation == stamp {
          stop()
          fail("如需语音输入，请在系统设置里允许 PersonOS 使用麦克风和语音识别。")
        }
        return
      }
      guard generation == stamp else { return }
      let audio = AVAudioEngine()
      let input = audio.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.channelCount > 0, format.sampleRate > 0 else {
        stop()
        fail("没有可用的麦克风。")
        return
      }
      let buffer = SFSpeechAudioBufferRecognitionRequest()
      buffer.requiresOnDeviceRecognition = true
      buffer.shouldReportPartialResults = true
      request = buffer
      engine = audio
      input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.audioTap(buffer))
      do {
        audio.prepare()
        try audio.start()
      } catch {
        stop()
        fail(error.localizedDescription)
        return
      }
      task = recognizer.recognitionTask(with: buffer) { [weak self] result, error in
        let text = result?.bestTranscription.formattedString
        let finished = result?.isFinal == true
        Task { @MainActor in
          guard let self, self.generation == stamp else { return }
          if let text, !text.isEmpty { update(text) }
          if finished || error != nil { self.stop() }
          if error != nil && !finished { fail("本机语音识别已停止。可以检查中文听写是否可用，或直接输入。") }
        }
      }
      timeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(55))
        if self?.generation == stamp { self?.stop() }
      }
    }
  }
  private nonisolated static func audioTap(_ request: SFSpeechAudioBufferRecognitionRequest)
    -> AVAudioNodeTapBlock
  {
    { buffer, _ in request.append(buffer) }
  }
  func stop() {
    generation = UUID()
    timeout?.cancel()
    timeout = nil
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
    request?.endAudio()
    request = nil
    task?.cancel()
    task = nil
    active = false
  }
}
