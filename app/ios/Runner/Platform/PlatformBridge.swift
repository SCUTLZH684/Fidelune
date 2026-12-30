import Flutter

/// 正式工程 Pigeon 处理器装配入口（D02）；后续业务方法随消费者在同一契约扩展。
final class PlatformBridge {
  let sandboxApi: SandboxFileBridge
  let lifecycleApi: AppLifecycleBridge

  init(messenger: FlutterBinaryMessenger, layout: SandboxLayoutManager = SandboxLayoutManager()) {
    let sandbox = SandboxFileBridge()
    sandboxApi = sandbox
    SandboxFileHostApiSetup.setUp(binaryMessenger: messenger, api: sandbox)

    let flutterApi = AppLifecycleFlutterApi(binaryMessenger: messenger)
    let lifecycle = AppLifecycleBridge(layout: layout, sink: PigeonLifecycleSink(api: flutterApi))
    lifecycleApi = lifecycle
    AppLifecycleHostApiSetup.setUp(binaryMessenger: messenger, api: lifecycle)
  }
}
