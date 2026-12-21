import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    private var layout: SandboxLayoutManager?
    private var identityTable: OpaqueFileIdentityTable?
    private var playbackBridge: PlaybackBridgeService?
    private var fileMutationExecutor: FileMutationExecutor?
    private var lifecycleBridge: AppLifecycleBridge?
    private var metadataProbeBridge: MetadataProbeBridge?

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        // Linker anchor: guarantee Release dead-stripping keeps all dart:ffi TagLib/uchardet symbols.
        let metaAbiVersion = fidelune_meta_bridge_anchor()
        NSLog("Fidelune metadata bridge ABI v%u anchored", metaAbiVersion)

        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

        let messenger = engineBridge.applicationRegistrar.messenger()

        do {
            let sandboxLayout = try SandboxLayoutManager()
            sandboxLayout.enforceDatabaseProtection()
            DiagnosticsLogger.shared.prepareStorage(customAppSupportURL: sandboxLayout.appSupportURL)

            let idTable = OpaqueFileIdentityTable()

            let playbackEventApi = PlaybackEventFlutterApi(binaryMessenger: messenger)
            let snapshotEventApi = SandboxSnapshotFlutterApi(binaryMessenger: messenger)
            let lifecycleEventApi = AppLifecycleFlutterApi(binaryMessenger: messenger)

            let playback = PlaybackBridgeService(
                layout: sandboxLayout,
                eventApi: playbackEventApi
            )
            let fileExecutor = FileMutationExecutor(
                layout: sandboxLayout,
                identityTable: idTable,
                snapshotApi: snapshotEventApi
            )
            let lifecycle = AppLifecycleBridge(
                layout: sandboxLayout,
                flutterApi: lifecycleEventApi,
                onForegroundChanged: { [weak playback] active in
                    playback?.setForegroundActive(active)
                },
                onWillEnterBackgroundHook: { [weak playback] in
                    playback?.flushCheckpointForBackground()
                }
            )
            let metadataProbe = MetadataProbeBridge(
                layout: sandboxLayout,
                identityTable: idTable
            )

            PlaybackHostApiSetup.setUp(binaryMessenger: messenger, api: playback)
            SandboxFileHostApiSetup.setUp(binaryMessenger: messenger, api: fileExecutor)
            AppLifecycleHostApiSetup.setUp(binaryMessenger: messenger, api: lifecycle)
            MetadataProbeHostApiSetup.setUp(binaryMessenger: messenger, api: metadataProbe)

            self.layout = sandboxLayout
            self.identityTable = idTable
            self.playbackBridge = playback
            self.fileMutationExecutor = fileExecutor
            self.lifecycleBridge = lifecycle
            self.metadataProbeBridge = metadataProbe
        } catch {
            NSLog("Fidelune native bridge initialization failed: %@", error.localizedDescription)
        }
    }
}
