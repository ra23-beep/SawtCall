import ReplayKit
import TXLiteAVSDK_ReplayKitExt

/// Broadcast Upload Extension: iOS hands us the screen frames, TRTC's ReplayKitExt
/// forwards them to the main app, which encodes them into the (encrypted) call.
final class SampleHandler: RPBroadcastSampleHandler, TXReplayKitExtDelegate {
    static let appGroup = "group.com.sawtcall.app"

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        TXReplayKitExt.sharedInstance().setup(withAppGroup: Self.appGroup, delegate: self)
    }

    override func broadcastPaused() {
        TXReplayKitExt.sharedInstance().broadcastPaused()
    }

    override func broadcastResumed() {
        TXReplayKitExt.sharedInstance().broadcastResumed()
    }

    override func broadcastFinished() {
        TXReplayKitExt.sharedInstance().broadcastFinished()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .video, .audioApp:
            TXReplayKitExt.sharedInstance().send(sampleBuffer, with: sampleBufferType)
        default:
            break
        }
    }

    func broadcastFinished(_ broadcast: TXReplayKitExt, reason: TXReplayKitExtReason) {
        let message: String
        switch reason {
        case .requestedByMain: message = "وقفت مشاركة الشاشة"
        case .disconnected: message = "انقطع الاتصال بتطبيق صوت"
        case .versionMismatch: message = "نسخة غير متوافقة"
        @unknown default: message = "انتهت مشاركة الشاشة"
        }
        finishBroadcastWithError(NSError(domain: "Sawt", code: 0, userInfo: [NSLocalizedFailureReasonErrorKey: message]))
    }
}
