#if os(iOS)
    import AVFoundation
    import DictKit

    /// Reads headwords aloud with the on-device voice for the dictionary's language.
    ///
    /// One synthesizer for the whole app, so pronunciations never overlap and aren't cut off when
    /// the view that started one goes away.
    @MainActor
    public final class Pronouncer: NSObject {
        public static let shared = Pronouncer()

        private let synthesizer = AVSpeechSynthesizer()
        private var currentUtterance: AVSpeechUtterance?
        /// True from a `stopSpeaking` call until its delegate callback is handled.
        private var isStopping = false
        /// What to say once the word being spoken has stopped. Speaking straight after
        /// `stopSpeaking` can be dropped, so the next word waits for the cancel callback.
        private var pending: AVSpeechUtterance?
        private var isSessionConfigured = false
        /// Bumped by each `speak`, so a word replaced while the session was activating stays quiet.
        private var activation = 0
        /// `setActive` blocks while the audio server reconfigures, so it runs off the main thread.
        /// A serial queue keeps activations and deactivations in the order they were asked for.
        private nonisolated static let sessionQueue = DispatchQueue(label: "org.normalengineering.words.pronouncer.session")
        /// `speechVoices()` is slow, and views ask on every render whether a word can be spoken.
        private var voices: [String: AVSpeechSynthesisVoice?] = [:]

        override private init() {
            super.init()
            synthesizer.delegate = self
            // A voice downloaded in Settings can make a new language speakable.
            NotificationCenter.default.addObserver(
                forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.voices.removeAll() }
            }
        }

        public func canPronounce(language: String?) -> Bool {
            voice(for: language) != nil
        }

        public func pronounce(_ text: String, language: String?) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let voice = voice(for: language) else { return }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
            if isStopping {
                pending = utterance
            } else if currentUtterance != nil || synthesizer.isSpeaking {
                pending = utterance
                if synthesizer.stopSpeaking(at: .immediate) {
                    isStopping = true
                } else {
                    pending = nil
                    speak(utterance)
                }
            } else {
                pending = nil
                speak(utterance)
            }
        }

        private func speak(_ utterance: AVSpeechUtterance) {
            let session = AVAudioSession.sharedInstance()
            if !isSessionConfigured {
                // Playback, so the word is heard with the Ring/Silent switch on: it was tapped to
                // be heard. A voice prompt ducks music and pauses podcasts while it plays.
                if (try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])) != nil {
                    isSessionConfigured = true
                }
            }
            currentUtterance = utterance
            activation += 1
            let activation = activation
            Self.sessionQueue.async { [weak self] in
                try? AVAudioSession.sharedInstance().setActive(true)
                Task { @MainActor in self?.sessionDidActivate(activation) }
            }
        }

        private func sessionDidActivate(_ activation: Int) {
            guard activation == self.activation, let currentUtterance else { return }
            synthesizer.speak(currentUtterance)
        }

        private func didStop(_ finishedID: ObjectIdentifier) {
            if let current = currentUtterance {
                guard ObjectIdentifier(current) == finishedID else { return }
            } else if !isStopping {
                return
            }
            currentUtterance = nil
            isStopping = false
            if let pending {
                self.pending = nil
                speak(pending)
            } else if !synthesizer.isSpeaking {
                // Give music and podcasts their volume back.
                Self.sessionQueue.async {
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }

        private func voice(for language: String?) -> AVSpeechSynthesisVoice? {
            guard let language, !language.isEmpty else { return nil }
            if let cached = voices[language] { return cached }
            // "en" → the best installed voice for any region of "en".
            let base = DictionaryLanguages.base(language)
            let voice = AVSpeechSynthesisVoice(language: language) ?? (base.isEmpty ? nil : AVSpeechSynthesisVoice.speechVoices()
                .filter { DictionaryLanguages.base($0.language) == base }
                .max { $0.quality.rawValue < $1.quality.rawValue })
            voices[language] = voice
            return voice
        }
    }

    extension Pronouncer: AVSpeechSynthesizerDelegate {
        public nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor in self.didStop(id) }
        }

        public nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor in self.didStop(id) }
        }
    }
#endif
