import AppKit

/// Lets an MCP client use the app: `FadeSplit --mcp` opens the window as usual and also
/// answers JSON-RPC messages, one per line, on standard input and output.
@MainActor
final class MCPServer {
    /// Clients up to 2025-11-25 open with `initialize`; newer ones name the version in every request.
    private static let version = "2026-07-28"
    private static let olderVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let serverInfo = [
        "name": "fadesplit",
        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    ]

    private struct RPCError: Error {
        let code: Int
        let message: String
        var unsupportedVersion: String?
    }

    private let model: SplitModel

    init(model: SplitModel) {
        self.model = model
    }

    /// Serves the client until it closes the input, then quits the app.
    func run() async {
        signal(SIGPIPE, SIG_IGN)
        var line = Data()
        do {
            for try await byte in FileHandle.standardInput.bytes {
                if byte != UInt8(ascii: "\n") {
                    line.append(byte)
                } else {
                    if let reply = reply(to: line) { try FileHandle.standardOutput.write(contentsOf: reply + [byte]) }
                    line.removeAll()
                }
            }
        } catch {}
        // Let a running conversion finish its files.
        while model.isWorking || model.isChoosing { try? await Task.sleep(for: .milliseconds(200)) }
        NSApp.terminate(nil)
    }

    /// The answer to one message; nil for notifications and empty lines.
    func reply(to line: Data) -> Data? {
        guard !line.allSatisfy({ $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: " ") }) else { return nil }
        var message: [String: Any] = ["jsonrpc": "2.0"]
        do {
            guard let json = try? JSONSerialization.jsonObject(with: line) else {
                throw RPCError(code: -32700, message: "Parse error")
            }
            let request = json as? [String: Any]
            message["id"] = request?["id"]
            guard let request, let method = request["method"] as? String else {
                throw RPCError(code: -32600, message: "Invalid request")
            }
            guard message["id"] != nil else { return nil }
            message["result"] = try result(of: method, request["params"] as? [String: Any] ?? [:])
        } catch let error as RPCError {
            var details: [String: Any] = ["code": error.code, "message": error.message]
            if let requested = error.unsupportedVersion {
                details["data"] = ["supported": [Self.version] + Self.olderVersions, "requested": requested]
            }
            message["error"] = details
            if message["id"] == nil { message["id"] = NSNull() }
        } catch {
            message["error"] = ["code": -32603, "message": error.localizedDescription]
        }
        return try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func result(of method: String, _ params: [String: Any]) throws -> [String: Any] {
        let meta = params["_meta"] as? [String: Any]
        if let requested = meta?["io.modelcontextprotocol/protocolVersion"] as? String, requested != Self.version {
            throw RPCError(code: -32022, message: "Unsupported protocol version", unsupportedVersion: requested)
        }
        let cache: [String: Any] = ["resultType": "complete", "ttlMs": 3_600_000, "cacheScope": "public"]
        switch method {
        case "server/discover":
            return cache.merging([
                "supportedVersions": [Self.version] + Self.olderVersions, "capabilities": ["tools": [:]],
                "_meta": ["io.modelcontextprotocol/serverInfo": Self.serverInfo]
            ]) { $1 }
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return ["protocolVersion": Self.olderVersions.contains(requested) ? requested : Self.olderVersions[0],
                    "capabilities": ["tools": [:]], "serverInfo": Self.serverInfo]
        case "ping":
            return [:]
        case "tools/list":
            return cache.merging(["tools": Self.tools]) { $1 }
        case "tools/call":
            guard let name = params["name"] as? String, Self.tools.contains(where: { $0["name"] as? String == name })
            else { throw RPCError(code: -32602, message: "Unknown tool") }
            do {
                return ["resultType": "complete", "isError": false,
                        "content": [try call(name, params["arguments"] as? [String: Any] ?? [:])]]
            } catch {
                return ["resultType": "complete", "isError": true,
                        "content": [["type": "text", "text": error.localizedDescription]]]
            }
        default:
            throw RPCError(code: -32601, message: "Method not found")
        }
    }

    // MARK: Tools

    private static let tools: [[String: Any]] = [
        tool("get_state", "The mixes with their status, the options, the phase, the total progress and the last error."),
        tool("add_mixes", "Add audio files to the list, like dropping them on the window. After a finished conversion this starts a new list.",
             ["paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths"]], required: ["paths"]),
        tool("remove_mix", "Remove a mix from the list.",
             ["id": ["type": "string", "description": "The id from get_state"]], required: ["id"]),
        tool("set_options", "Change how the tracks are saved. Options that are left out stay as they are.", [
            "layout": ["type": "string", "enum": ["together", "separate"],
                       "description": "All tracks in one folder, or each mix in its own folder"],
            "name": ["type": "string", "description": "Track name for layout together; empty means the name of each mix"],
            "skip_duplicates": ["type": "boolean"]
        ]),
        tool("split", "Start splitting all mixes. Returns at once; follow it with get_state until the phase is finished, or ready with an error.",
             ["output": ["type": "string", "description": "Absolute path of an existing folder; if left out, the user chooses one in the app"]]),
        tool("list_tracks", "The tracks of the last conversion: mix, start and end in seconds, and the file or the track it repeats."),
        tool("screenshot", "A picture of the app window.")
    ]

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:],
                             required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false]]
    }

    private func call(_ tool: String, _ arguments: [String: Any]) throws -> [String: Any] {
        if ["add_mixes", "remove_mix", "set_options", "split"].contains(tool) {
            if model.isWorking { throw SplitError("A conversion is running.") }
            if model.isChoosing { throw SplitError("The user is choosing a folder in the app.") }
        }
        switch tool {
        case "add_mixes":
            guard let paths = arguments["paths"] as? [String], !paths.isEmpty else {
                throw SplitError("“paths” must be a list of file paths.")
            }
            model.add(try paths.map { path in
                var isFolder: ObjCBool = false
                guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
                      !isFolder.boolValue else { throw SplitError("There is no file at \(path).") }
                guard FileManager.default.isReadableFile(atPath: path) else {
                    throw SplitError("macOS does not let the app read \(path). Drop the file on the window instead.")
                }
                return URL(filePath: path)
            })
        case "remove_mix":
            guard model.phase == .ready else { throw SplitError("The conversion is finished. Add mixes to start a new list.") }
            guard let id = arguments["id"] as? String, let mix = model.mixes.first(where: { $0.id.uuidString == id })
            else { throw SplitError("There is no mix with this id.") }
            model.remove(mix)
        case "set_options":
            let layout = try argument("layout", arguments, as: String.self).map { value in
                guard let layout = SplitOptions.Layout(rawValue: value) else {
                    throw SplitError("“layout” must be “together” or “separate”.")
                }
                return layout
            }
            let name = try argument("name", arguments, as: String.self)
            let skipDuplicates = try argument("skip_duplicates", arguments, as: Bool.self)
            model.layout = layout ?? model.layout
            model.name = name ?? model.name
            model.skipDuplicates = skipDuplicates ?? model.skipDuplicates
        case "split":
            guard model.phase == .ready, !model.mixes.isEmpty else { throw SplitError("Add mixes first.") }
            if let path = try argument("output", arguments, as: String.self) {
                var isFolder: ObjCBool = false
                guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
                      isFolder.boolValue else { throw SplitError("There is no folder at \(path).") }
                model.startSplit(to: URL(filePath: path, directoryHint: .isDirectory))
            } else {
                model.chooseFolderAndSplit()
            }
            return text("Started.")
        case "list_tracks":
            return try text(json: model.tracks().map { track in
                var row: [String: Any] = ["mix": track.source, "position": track.position,
                                          "start": track.start, "end": track.end]
                row["file"] = track.file
                row["duplicate_of"] = track.original.map { ["mix": $0.source, "position": $0.position] }
                return row
            })
        case "screenshot":
            guard let view = NSApp?.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw SplitError("The window is closed.")
            }
            view.cacheDisplay(in: view.bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else {
                throw SplitError("The picture could not be made.")
            }
            return ["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]
        default:
            break
        }
        return try text(json: state)
    }

    private func argument<T>(_ name: String, _ arguments: [String: Any], as type: T.Type) throws -> T? {
        guard let value = arguments[name] else { return nil }
        guard let value = value as? T else { throw SplitError("“\(name)” has the wrong type.") }
        return value
    }

    private var state: [String: Any] {
        var state: [String: Any] = [
            "progress": (model.progress * 100).rounded() / 100,
            "options": ["layout": model.layout.rawValue, "name": model.name, "skip_duplicates": model.skipDuplicates],
            "mixes": model.mixes.map { mix in
                var row: [String: Any] = ["id": mix.id.uuidString, "path": mix.url.path(percentEncoded: false)]
                switch mix.state {
                case .waiting: row["status"] = "waiting"
                case .analyzing: row["status"] = "analyzing"
                case .analyzed(let tracks):
                    row["status"] = "analyzed"
                    row["tracks"] = tracks
                case .done(let tracks, let skipped):
                    row["status"] = "done"
                    row["tracks"] = tracks
                    row["skipped_duplicates"] = skipped
                case .failed(let message):
                    row["status"] = "failed"
                    row["error"] = message
                }
                return row
            }
        ]
        state["phase"] = switch model.phase {
        case .ready: "ready"
        case .listening: "listening"
        case .matching: "matching"
        case .saving: "saving"
        case .finished: "finished"
        }
        state["error"] = model.error
        return state
    }

    private func text(_ text: String) -> [String: Any] {
        ["type": "text", "text": text]
    }

    private func text(json: Any) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        return text(String(decoding: data, as: UTF8.self))
    }
}
