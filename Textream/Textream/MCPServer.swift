//
//  MCPServer.swift
//  Textream
//
//  A minimal Model Context Protocol server (Streamable HTTP transport, JSON
//  responses only) so AI assistants such as Claude can send scripts to the
//  teleprompter and read or change its settings.
//
//  Security: the listener binds to the loopback interface only, and requests
//  that carry a non-local Origin header are rejected (DNS rebinding protection).
//

import Foundation
import Network

final class MCPServer {
    private var listener: NWListener?

    static let defaultPort: UInt16 = 7676
    static let endpointPath = "/mcp"
    private static let maxRequestSize = 4 * 1024 * 1024
    private static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    var port: UInt16 { NotchSettings.shared.mcpServerPort }
    var isRunning: Bool { listener != nil }
    var endpointURL: String { "http://127.0.0.1:\(port)\(Self.endpointPath)" }

    // MARK: - Lifecycle

    func start() {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        params.allowLocalEndpointReuse = true

        do {
            listener = try NWListener(using: params)
        } catch {
            return
        }
        listener?.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.listener?.cancel()
                self?.listener = nil
            }
        }
        listener?.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        listener?.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: - HTTP

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]   // lowercased names
        let body: Data
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: .main)
        receive(on: conn, buffer: Data())
    }

    private func receive(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            guard error == nil else { conn.cancel(); return }

            var buffer = buffer
            if let data { buffer.append(data) }

            if buffer.count > Self.maxRequestSize {
                self.send(status: "413 Payload Too Large", body: nil, on: conn)
                return
            }

            switch Self.parseRequest(buffer) {
            case .complete(let request):
                self.respond(to: request, on: conn)
            case .invalid:
                self.send(status: "400 Bad Request", body: nil, on: conn)
            case .tooLarge:
                self.send(status: "413 Payload Too Large", body: nil, on: conn)
            case .incomplete:
                if isComplete {
                    conn.cancel()
                } else {
                    self.receive(on: conn, buffer: buffer)
                }
            }
        }
    }

    private enum ParseResult {
        case complete(HTTPRequest)
        case incomplete
        case invalid
        case tooLarge
    }

    private static func parseRequest(_ data: Data) -> ParseResult {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return .incomplete }
        guard let headerText = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid
        }

        var lines = headerText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let bodyStart = headerEnd.upperBound
        let body: Data

        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            switch decodeChunked(data[bodyStart...]) {
            case .complete(let decoded): body = decoded
            case .incomplete: return .incomplete
            case .invalid: return .invalid
            case .tooLarge: return .tooLarge
            }
        } else {
            let contentLength = Int(headers["content-length"] ?? "0") ?? -1
            guard contentLength >= 0 else { return .invalid }
            guard contentLength <= maxRequestSize else { return .tooLarge }

            let available = data.distance(from: bodyStart, to: data.endIndex)
            guard available >= contentLength else { return .incomplete }
            body = Data(data[bodyStart..<data.index(bodyStart, offsetBy: contentLength)])
        }

        let rawPath = String(requestLine[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        return .complete(HTTPRequest(
            method: String(requestLine[0]).uppercased(),
            path: path,
            headers: headers,
            body: body
        ))
    }

    private enum ChunkedResult {
        case complete(Data)
        case incomplete
        case invalid
        case tooLarge
    }

    /// Decodes a `Transfer-Encoding: chunked` body (trailers are ignored).
    private static func decodeChunked(_ data: Data) -> ChunkedResult {
        let crlf = Data("\r\n".utf8)
        var decoded = Data()
        var cursor = data.startIndex

        while true {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else { return .incomplete }
            guard let sizeLine = String(data: data[cursor..<lineEnd.lowerBound], encoding: .ascii),
                  let size = Int(sizeLine.split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? "", radix: 16),
                  size >= 0 else {
                return .invalid
            }
            let chunkStart = lineEnd.upperBound

            if size == 0 {
                // Last chunk: wait for the empty line that ends the (optional) trailers.
                let rest = data[chunkStart...]
                if rest.starts(with: crlf) || rest.range(of: Data("\r\n\r\n".utf8)) != nil {
                    return .complete(decoded)
                }
                return .incomplete
            }

            guard decoded.count + size <= maxRequestSize else { return .tooLarge }
            guard data.distance(from: chunkStart, to: data.endIndex) >= size + 2 else { return .incomplete }

            let chunkEnd = data.index(chunkStart, offsetBy: size)
            decoded.append(data[chunkStart..<chunkEnd])
            guard data[chunkEnd..<data.index(chunkEnd, offsetBy: 2)] == crlf else { return .invalid }
            cursor = data.index(chunkEnd, offsetBy: 2)
        }
    }

    /// Requests without an Origin come from local tools (CLIs, MCP clients) and are
    /// allowed. Browsers send one on cross-origin requests; only this server's own
    /// origin passes. "null" (sandboxed iframes, file:// pages) is rejected.
    private func isAllowedOrigin(_ origin: String?) -> Bool {
        guard let origin, !origin.isEmpty else { return true }
        guard origin != "null",
              let components = URLComponents(string: origin),
              let host = components.host?.lowercased() else { return false }
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        return isLoopback && components.port == Int(port)
    }

    private func respond(to request: HTTPRequest, on conn: NWConnection) {
        guard request.path == Self.endpointPath else {
            send(status: "404 Not Found", body: nil, on: conn)
            return
        }
        guard isAllowedOrigin(request.headers["origin"]) else {
            send(status: "403 Forbidden", body: nil, on: conn)
            return
        }
        guard request.method == "POST" else {
            // No server-initiated stream and no sessions to delete.
            send(status: "405 Method Not Allowed", body: nil, extraHeaders: ["Allow: POST"], on: conn)
            return
        }
        // Requiring JSON means a browser can't send a "simple" cross-origin POST
        // (text/plain, form data) without a CORS preflight, which we never approve.
        guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
            send(status: "415 Unsupported Media Type", body: nil, on: conn)
            return
        }

        guard let json = try? JSONSerialization.jsonObject(with: request.body) else {
            sendJSON(Self.errorResponse(id: NSNull(), code: -32700, message: "Parse error"), on: conn)
            return
        }

        if let batch = json as? [Any] {
            let responses = batch.compactMap { handleMessage($0) }
            if responses.isEmpty {
                send(status: "202 Accepted", body: nil, on: conn)
            } else {
                sendJSON(responses, on: conn)
            }
        } else if let response = handleMessage(json) {
            sendJSON(response, on: conn)
        } else {
            send(status: "202 Accepted", body: nil, on: conn)
        }
    }

    private func sendJSON(_ object: Any, on conn: NWConnection) {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        send(status: "200 OK", body: body, contentType: "application/json", on: conn)
    }

    private func send(
        status: String,
        body: Data?,
        contentType: String? = nil,
        extraHeaders: [String] = [],
        on conn: NWConnection
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        if let contentType { header += "Content-Type: \(contentType)\r\n" }
        header += "Content-Length: \(body?.count ?? 0)\r\n"
        header += "Cache-Control: no-store\r\n"
        for extra in extraHeaders { header += "\(extra)\r\n" }
        header += "Connection: close\r\n\r\n"

        var data = Data(header.utf8)
        if let body { data.append(body) }
        conn.send(content: data, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: - JSON-RPC

    /// Returns a response for requests, nil for notifications and responses.
    private func handleMessage(_ message: Any) -> [String: Any]? {
        guard let message = message as? [String: Any],
              message["jsonrpc"] as? String == "2.0" else {
            return Self.errorResponse(id: NSNull(), code: -32600, message: "Invalid Request")
        }
        guard let method = message["method"] as? String else {
            return nil // a response from the client; nothing to do
        }
        guard let id = message["id"], !(id is NSNull) else {
            return nil // notification (e.g. notifications/initialized)
        }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return Self.result(id: id, initializeResult(params: params))
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": MCPTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return Self.errorResponse(id: id, code: -32602, message: "Missing tool name")
            }
            guard MCPTools.names.contains(name) else {
                return Self.errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return Self.result(id: id, MCPTools.call(name: name, arguments: arguments))
        default:
            return Self.errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func initializeResult(params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String ?? ""
        let version = Self.supportedProtocolVersions.contains(requested)
            ? requested
            : Self.supportedProtocolVersions[0]
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return [
            "protocolVersion": version,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "textream", "title": "Textream", "version": appVersion],
            "instructions": """
                Textream is a macOS teleprompter. Use show_text to put a script on the \
                teleprompter and start it, get_script / set_script to read or replace the \
                pages in the editor, and get_settings / update_settings to read or change \
                appearance and behavior settings.
                """,
        ]
    }

    private static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
}

// MARK: - Tools

enum MCPTools {
    static let definitions: [[String: Any]] = [
        [
            "name": "show_text",
            "title": "Show text on teleprompter",
            "description": "Show the given text on the Textream teleprompter and start it right away. Does not change the pages in the editor.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "description": "The script to show."],
                ],
                "required": ["text"],
            ],
        ],
        [
            "name": "get_script",
            "title": "Get script",
            "description": "Read the pages currently in the Textream editor, which page is selected, whether there are unsaved changes and whether the teleprompter is showing.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "set_script",
            "title": "Set script",
            "description": "Replace the pages in the Textream editor. If the editor has unsaved changes this fails unless discardUnsavedChanges is true; ask the user before discarding their work. Optionally start the teleprompter from the first page.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "pages": [
                        "type": "array",
                        "items": ["type": "string"],
                        "minItems": 1,
                        "description": "The script, one string per page.",
                    ],
                    "discardUnsavedChanges": [
                        "type": "boolean",
                        "description": "Replace the pages even if the editor has unsaved changes.",
                    ],
                    "startReading": [
                        "type": "boolean",
                        "description": "Start the teleprompter from the first page after replacing the script.",
                    ],
                ],
                "required": ["pages"],
            ],
            "annotations": ["destructiveHint": true],
        ],
        [
            "name": "get_settings",
            "title": "Get settings",
            "description": "Read Textream's teleprompter settings (appearance, guidance, reading, external display).",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "update_settings",
            "title": "Update settings",
            "description": "Change one or more Textream settings. Only the given keys change. Either all values are applied or, if any is invalid, none.",
            "inputSchema": [
                "type": "object",
                "properties": MCPSettings.schemaProperties,
                "additionalProperties": false,
            ],
            "annotations": ["idempotentHint": true],
        ],
    ]

    static let names: Set<String> = Set(definitions.compactMap { $0["name"] as? String })

    static func call(name: String, arguments: [String: Any]) -> [String: Any] {
        let service = TextreamService.shared
        switch name {
        case "show_text":
            guard let text = arguments["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return error("text must be a non-empty string.")
            }
            guard !service.directorIsReading else {
                return error("Director Mode is reading a script. Stop it in Textream first.")
            }
            service.readText(text)
            let wordCount = splitTextIntoWords(text.trimmingCharacters(in: .whitespacesAndNewlines)).count
            return success(["showing": true, "wordCount": wordCount])

        case "get_script":
            return success(scriptState())

        case "set_script":
            guard let pages = arguments["pages"] as? [String], !pages.isEmpty else {
                return error("pages must be a non-empty array of strings.")
            }
            guard !service.directorIsReading else {
                return error("Director Mode is reading a script. Stop it in Textream first.")
            }
            let discard = boolValue(arguments["discardUnsavedChanges"]) ?? false
            if service.hasUnsavedChanges && !discard {
                return error("The editor has unsaved changes. Ask the user, then call again with discardUnsavedChanges: true to replace them.")
            }
            service.pages = pages
            service.currentPageIndex = 0
            service.readPages.removeAll()
            if boolValue(arguments["startReading"]) == true {
                guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    return error("The script was replaced, but every page is empty, so there is nothing to read.")
                }
                service.startAllPages()
            }
            return success(scriptState())

        case "get_settings":
            return success(MCPSettings.currentValues())

        case "update_settings":
            switch MCPSettings.apply(arguments) {
            case .success:
                return success(MCPSettings.currentValues())
            case .failure(let message):
                return error(message.text)
            }

        default:
            return error("Unknown tool: \(name)")
        }
    }

    private static func scriptState() -> [String: Any] {
        let service = TextreamService.shared
        var state: [String: Any] = [
            "pages": service.pages,
            "currentPageIndex": service.currentPageIndex,
            "hasUnsavedChanges": service.hasUnsavedChanges,
            "isPrompterShowing": service.overlayController.isShowing,
            "directorModeReading": service.directorIsReading,
        ]
        if let url = service.currentFileURL {
            state["fileName"] = url.lastPathComponent
        }
        return state
    }

    private static func success(_ value: [String: Any]) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return [
            "content": [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]],
            "structuredContent": value,
        ]
    }

    private static func error(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }
}

// MARK: - Settings exposed over MCP

/// JSON numbers and booleans both arrive as NSNumber; tell them apart.
private func boolValue(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
}

private func numberValue(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.doubleValue
}

struct MCPSettingsError: Error {
    let text: String
}

enum MCPSettings {
    private struct Setting {
        let key: String
        let schema: [String: Any]
        let get: () -> Any
        /// Validates a value and returns the closure that applies it.
        let prepare: (Any) -> Result<() -> Void, MCPSettingsError>
    }

    private static var settings: NotchSettings { NotchSettings.shared }

    private static func choice<E: CaseIterable & RawRepresentable>(
        _ key: String,
        _ description: String,
        _ keyPath: ReferenceWritableKeyPath<NotchSettings, E>
    ) -> Setting where E.RawValue == String {
        let options = E.allCases.map(\.rawValue)
        return Setting(
            key: key,
            schema: ["type": "string", "enum": options, "description": description],
            get: { settings[keyPath: keyPath].rawValue },
            prepare: { value in
                guard let raw = value as? String, let parsed = E(rawValue: raw) else {
                    return .failure(MCPSettingsError(text: "\(key) must be one of: \(options.joined(separator: ", "))."))
                }
                return .success { settings[keyPath: keyPath] = parsed }
            }
        )
    }

    private static func toggle(
        _ key: String,
        _ description: String,
        _ keyPath: ReferenceWritableKeyPath<NotchSettings, Bool>
    ) -> Setting {
        Setting(
            key: key,
            schema: ["type": "boolean", "description": description],
            get: { settings[keyPath: keyPath] },
            prepare: { value in
                guard let flag = boolValue(value) else {
                    return .failure(MCPSettingsError(text: "\(key) must be true or false."))
                }
                return .success { settings[keyPath: keyPath] = flag }
            }
        )
    }

    private static func number(
        _ key: String,
        _ description: String,
        range: ClosedRange<Double>,
        get: @escaping () -> Double,
        set: @escaping (Double) -> Void
    ) -> Setting {
        Setting(
            key: key,
            schema: [
                "type": "number",
                "minimum": range.lowerBound,
                "maximum": range.upperBound,
                "description": description,
            ],
            get: get,
            prepare: { value in
                guard let number = numberValue(value), range.contains(number) else {
                    return .failure(MCPSettingsError(text: "\(key) must be a number from \(range.lowerBound) to \(range.upperBound)."))
                }
                return .success { set(number) }
            }
        )
    }

    private static let all: [Setting] = [
        // Appearance
        choice("fontSizePreset", "Overlay font size.", \.fontSizePreset),
        choice("fontFamilyPreset", "Font family.", \.fontFamilyPreset),
        choice("fontColorPreset", "Color of text that has been read.", \.fontColorPreset),
        choice("cueColorPreset", "Color of text that has not been read yet.", \.cueColorPreset),
        choice("cueBrightness", "Brightness of text that has not been read yet.", \.cueBrightness),
        number(
            "notchWidth", "Overlay width in points.",
            range: Double(NotchSettings.minWidth)...Double(NotchSettings.maxWidth),
            get: { Double(settings.notchWidth) }, set: { settings.notchWidth = CGFloat($0) }
        ),
        number(
            "textAreaHeight", "Overlay text area height in points.",
            range: Double(NotchSettings.minHeight)...Double(NotchSettings.maxHeight),
            get: { Double(settings.textAreaHeight) }, set: { settings.textAreaHeight = CGFloat($0) }
        ),

        // Guidance
        choice("listeningMode", "How the script advances: word tracking follows your voice, classic scrolls at a fixed speed, silencePaused scrolls while you speak.", \.listeningMode),
        number(
            "scrollSpeed", "Scroll speed in words per second, for classic and silencePaused modes.",
            range: 0.5...8,
            get: { settings.scrollSpeed }, set: { settings.scrollSpeed = $0 }
        ),

        // Reading
        choice("readingPosition", "Where the current line sits in the text area.", \.readingPosition),
        toggle("showParagraphDividers", "Show dividers between paragraphs.", \.showParagraphDividers),
        toggle("showLastSpokenWords", "Show the last recognized words under the text.", \.showLastSpokenWords),
        toggle("showElapsedTime", "Show the elapsed time.", \.showElapsedTime),
        toggle("autoNextPage", "Go to the next page automatically when a page is finished.", \.autoNextPage),
        Setting(
            key: "autoNextPageDelay",
            schema: ["type": "integer", "enum": [0, 1, 3, 5], "description": "Seconds to wait before going to the next page automatically."],
            get: { settings.autoNextPageDelay },
            prepare: { value in
                guard let number = numberValue(value), [0.0, 1, 3, 5].contains(number) else {
                    return .failure(MCPSettingsError(text: "autoNextPageDelay must be 0, 1, 3 or 5."))
                }
                return .success { settings.autoNextPageDelay = Int(number) }
            }
        ),

        // Teleprompter window
        choice("overlayMode", "Where the teleprompter appears: pinned to the notch, floating, or fullscreen.", \.overlayMode),
        toggle("floatingGlassEffect", "Use a glass background for the floating overlay.", \.floatingGlassEffect),
        number(
            "glassOpacity", "Opacity of the glass background.",
            range: 0...0.6,
            get: { settings.glassOpacity }, set: { settings.glassOpacity = $0 }
        ),
        toggle("overlayTransparency", "Make the overlay background transparent.", \.overlayTransparency),
        number(
            "overlayTransparencyOpacity", "Background opacity when overlay transparency is on.",
            range: 0.2...0.95,
            get: { settings.overlayTransparencyOpacity }, set: { settings.overlayTransparencyOpacity = $0 }
        ),
        toggle("followCursorWhenUndocked", "Let the floating overlay follow the mouse cursor.", \.followCursorWhenUndocked),
        toggle("hideFromScreenShare", "Hide the teleprompter from screen sharing and recordings.", \.hideFromScreenShare),
        toggle("keepScreenAwake", "Keep the screen awake while the teleprompter is showing.", \.keepScreenAwake),

        // External display
        choice("externalDisplayMode", "Output on an external display or Sidecar iPad.", \.externalDisplayMode),
        choice("mirrorAxis", "Flip direction when externalDisplayMode is mirror.", \.mirrorAxis),
    ]

    static var schemaProperties: [String: Any] {
        Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0.schema) })
    }

    static func currentValues() -> [String: Any] {
        Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0.get()) })
    }

    static func apply(_ values: [String: Any]) -> Result<Void, MCPSettingsError> {
        guard !values.isEmpty else {
            return .failure(MCPSettingsError(text: "Give at least one setting to change."))
        }
        let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
        var appliers: [() -> Void] = []
        var problems: [String] = []

        for (key, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let setting = byKey[key] else {
                problems.append("Unknown setting: \(key).")
                continue
            }
            switch setting.prepare(value) {
            case .success(let apply): appliers.append(apply)
            case .failure(let error): problems.append(error.text)
            }
        }

        guard problems.isEmpty else {
            return .failure(MCPSettingsError(text: "Nothing was changed. " + problems.joined(separator: " ")))
        }
        appliers.forEach { $0() }
        return .success(())
    }
}
