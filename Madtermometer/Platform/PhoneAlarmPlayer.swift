import AVFoundation
import AudioToolbox

/// Plays the alarm sound on repeat until stopped, with vibration.
/// Uses the playback audio category, so it is heard with the ring/silent switch
/// on silent while the app is open, and keeps playing if the screen locks.
@MainActor
final class PhoneAlarmPlayer: PhoneAlarm {
    private var player: AVAudioPlayer?
    private var vibration: Timer?
    private var sessionActive = false
    private(set) var isRinging = false

    func startRinging() {
        guard !isRinging else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            // Starting from the background only works when mixing with other audio.
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
        }
        sessionActive = true
        if let url = Bundle.main.url(forResource: "alarm", withExtension: "wav"),
           let p = try? AVAudioPlayer(contentsOf: url) {
            p.numberOfLoops = -1
            p.volume = 1
            isRinging = p.play()
            player = p
        }
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        let t = Timer(timeInterval: 1.6, repeats: true) { _ in
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        RunLoop.main.add(t, forMode: .common)
        vibration = t
    }

    func stopRinging() {
        player?.stop()
        player = nil
        vibration?.invalidate()
        vibration = nil
        isRinging = false
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
