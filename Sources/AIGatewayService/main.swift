import Darwin
import Foundation
import GatewayCore
import GatewayManagement
import GatewayProtocol
import GatewayTransport

do {
  let settings = try GatewaySettingsStore()
  let backend = LiveBackend(settings: settings)
  let providerDiscovery = ProviderDiscovery()
  let helperURL =
    CommandLine.arguments.contains("--foreground")
    ? nil
    : try GatewayCodeIdentity.applicationURL().appendingPathComponent(
      GatewayManagementConstants.menuBarRelativePath)
  let usageDisplay = UsageDisplayController(backend: backend, executable: helperURL)
  let management: ManagementListener? =
    CommandLine.arguments.contains("--foreground")
    ? nil
    : try ManagementListener(
      backend: backend, discovery: providerDiscovery, usageDisplay: usageDisplay)
  let menuBarManagement =
    helperURL == nil
    ? nil
    : try ManagementListener(
      backend: backend, discovery: providerDiscovery, usageDisplay: usageDisplay, menuBar: true)
  menuBarManagement?.start()
  management?.start()
  let usageTask = Task { await usageDisplay.run() }
  let server = GatewayServer(backend: backend)
  #if DEBUG
    let skipDiscovery = CommandLine.arguments.contains("--no-discovery")
  #else
    let skipDiscovery = false
  #endif
  let discovery = Task { await providerDiscovery.run(backend: backend, skip: skipDiscovery) }
  let operation = Task { try await server.run() }
  signal(SIGTERM, SIG_IGN)
  signal(SIGINT, SIG_IGN)
  let sources = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { operation.cancel() }
    source.resume()
    return source
  }
  do { try await operation.value } catch is CancellationError {}
  usageTask.cancel()
  await usageTask.value
  menuBarManagement?.stop()
  discovery.cancel()
  await backend.stop()
  management?.stop()
  for source in sources { source.cancel() }
} catch {
  FileHandle.standardError.write(Data((GatewayError.sanitized(error).message + "\n").utf8))
  exit(1)
}
