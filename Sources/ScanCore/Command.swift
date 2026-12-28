import Foundation

struct CommandResult {
  var status: Int32
  var output: Data
  var errors: Data
}

private final class Box: @unchecked Sendable { var data = Data() }

/// What programs started by this app get to see. It's fixed, because this app can have Full Disk Access, and settings such as
/// DEVELOPER_DIR or PATH could make a system program start something else with that access.
let fixedEnvironment: [String: String] = {
  var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
  if let me = getpwuid(getuid())?.pointee {
    env["HOME"] = String(cString: me.pw_dir)
    (env["USER"], env["LOGNAME"]) = (String(cString: me.pw_name), String(cString: me.pw_name))
  }
  var folder = [CChar](repeating: 0, count: 1024)
  if confstr(_CS_DARWIN_USER_TEMP_DIR, &folder, folder.count) > 0 { env["TMPDIR"] = String(decoding: folder.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) }
  return env
}()

/// Runs a program without a shell. Returns nil if it can't start runs out of time, or is told to stop.
/// Closes its pipes itself: left to Foundation they pile up, and an app opened from the Dock may have only 256 files open.
func run(_ program: String, _ arguments: [String], environment: [String: String]? = nil, timeout: Double, stop: (() -> Bool)? = nil) -> CommandResult? {
  autoreleasepool { runNow(program, arguments, environment: environment, timeout: timeout, stop: stop) }
}

private func runNow(_ program: String, _ arguments: [String], environment: [String: String]?, timeout: Double, stop: (() -> Bool)?) -> CommandResult? {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: program)
  p.arguments = arguments
  p.environment = environment ?? fixedEnvironment
  let out = Pipe(), err = Pipe()
  p.standardInput = FileHandle.nullDevice
  p.standardOutput = out
  p.standardError = err
  let finished = DispatchSemaphore(value: 0)
  p.terminationHandler = { _ in finished.signal() }
  do { try p.run() } catch {
    for pipe in [out, err] {
      try? pipe.fileHandleForReading.close()
      try? pipe.fileHandleForWriting.close()
    }
    return nil
  }
  for pipe in [out, err] { try? pipe.fileHandleForWriting.close() }

  // Drain both pipes while it runs, or a large output would block it.
  let outBox = Box(), errBox = Box()
  let readers = DispatchGroup()
  for (pipe, box) in [(out, outBox), (err, errBox)] {
    let handle = pipe.fileHandleForReading
    let thread = Thread {
      autoreleasepool { box.data = handle.readDataToEndOfFile() }
      try? handle.close()
      readers.leave()
    }
    readers.enter()
    thread.start()
  }
  var isDone = false
  if let stop {
    let end = Date().addingTimeInterval(timeout)
    while !isDone, !stop(), Date() < end { isDone = finished.wait(timeout: .now() + 0.1) == .success }
  } else { isDone = finished.wait(timeout: .now() + timeout) == .success }
  guard isDone else {
    p.terminate()
    if finished.wait(timeout: .now() + 2) != .success { kill(p.processIdentifier, SIGKILL) }
    return nil
  }
  guard readers.wait(timeout: .now() + 5) == .success else { return nil }
  return CommandResult(status: p.terminationStatus, output: outBox.data, errors: errBox.data)
}
