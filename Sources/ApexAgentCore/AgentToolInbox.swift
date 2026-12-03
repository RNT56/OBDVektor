import Foundation

/// A typed tool request written into the owner-only `.vector-agent` inbox by the MCP bridge
/// (or constructed directly by the in-app chat) and executed by the running OBDVektor app.
/// `ApexAgentCore` holds no vehicle or adapter code; it only validates tool schemas and ferries JSON.
public struct AgentInboxRequest: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public let client: String
    public let tool: String
    public let arguments: AgentJSON
    public let createdAt: Double
    public let expiresAt: Double

    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        client: String,
        tool: String,
        arguments: AgentJSON = .object([:]),
        now: Date = Date(),
        ttl: TimeInterval = 30
    ) {
        self.id = id
        self.sessionID = sessionID
        self.client = String(client.filter { $0.isLetter || $0.isNumber || " ._-".contains($0) }.prefix(80))
        self.tool = String(tool.prefix(80))
        self.arguments = arguments
        self.createdAt = now.timeIntervalSince1970
        self.expiresAt = now.addingTimeInterval(min(max(ttl, 1), 60)).timeIntervalSince1970
    }
}

/// Result written back by the OBDVektor app for one `AgentInboxRequest`.
public struct AgentInboxResponse: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let ok: Bool
    public let payload: AgentJSON
    public let error: String?
    public let completedAt: Double

    public init(id: UUID, ok: Bool, payload: AgentJSON, error: String? = nil, now: Date = Date()) {
        self.id = id
        self.ok = ok
        self.payload = payload
        self.error = error
        self.completedAt = now.timeIntervalSince1970
    }
}

/// Complete specification of one typed tool exposed over MCP and to the in-app assistant.
public struct AgentToolSpec: Sendable {
    public enum Transport: Sendable, Equatable {
        /// Served passively by the MCP bridge from the expiring UI snapshot.
        case passiveSnapshot
        /// Routed through the owner-only request inbox to the running OBDVektor app.
        case inbox
    }

    public let name: String
    public let description: String
    public let transport: Transport
    public let readOnlyHint: Bool
    public let idempotentHint: Bool
    public let schemaJSON: String
    public let allowedKeys: Set<String>
    public let requiredKeys: Set<String>
    public var destructiveHint = false

    public func inputSchemaObject() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(schemaJSON.utf8)) as? [String: Any])
            ?? ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false]
    }
}

/// Closed set of typed OBDVektor tools. Raw OBD/UDS commands are never exposed.
public enum AgentToolCatalog {
    public static let passiveToolNames: Set<String> = [
        "vector_status", "vector_signals", "vector_diagnostics",
        "vector_capabilities", "vector_vehicle_profile", "vector_context"
    ]

    public static let analystToolNames: Set<String> = [
        "vector_profile_fingerprint", "vector_discovery_results",
        "vector_request_sweep", "vector_request_stimulus",
        "vector_submit_draft", "vector_knowledge_lookup",
        "vector_list_candidates"
    ]

    public static let all: [AgentToolSpec] = [
        // Existing 6 passive read-only snapshot tools (zero arguments)
        AgentToolSpec(
            name: "vector_status",
            description: "Read OBDVektor connection state, snapshot age, and acquisition state.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_signals",
            description: "Read existing per-ECU measurements and retained history summaries, including units and timestamps.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_diagnostics",
            description: "Read existing fault codes, readiness, freeze frames, onboard monitor results, and raw parameter results.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_capabilities",
            description: "Read the vehicle's advertised PIDs and OBDVektor's decoded PID catalog.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_vehicle_profile",
            description: "Read the vehicle profile already held by OBDVektor. VIN follows the user's sharing preference.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_context",
            description: "Read the complete current OBDVektor analysis context already displayed by the app.",
            transport: .passiveSnapshot, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),

        AgentToolSpec(
            name: "vector_read_sensors",
            description: "Request fresh Mode 01 readings for up to eight advertised PIDs. Returns the responding ECUs, raw bytes, decoded values, units and sample times.",
            transport: .inbox, readOnlyHint: true, idempotentHint: false,
            schemaJSON: #"{"type":"object","properties":{"pids":{"type":"array","minItems":1,"maxItems":8,"uniqueItems":true,"items":{"type":"string","pattern":"^[0-9A-Fa-f]{2}$"}}},"required":["pids"],"additionalProperties":false}"#,
            allowedKeys: ["pids"], requiredKeys: ["pids"]
        ),
        AgentToolSpec(
            name: "vector_clear_emissions",
            description: "Clear emissions fault memory on the vehicle authorized by the operator. This erases emissions freeze frames and resets readiness. Get diagnostic_session and the current emissions_clear.ticket from vector_status. Reuse the same ticket on a retry to retrieve the previous outcome. Returns ECU acknowledgments and a fresh scan.",
            transport: .inbox, readOnlyHint: false, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{"session":{"type":"string","format":"uuid"},"ticket":{"type":"string","format":"uuid"}},"required":["session","ticket"],"additionalProperties":false}"#,
            allowedKeys: ["session","ticket"], requiredKeys: ["session","ticket"], destructiveHint: true
        ),
        AgentToolSpec(
            name: "vector_scan_faults",
            description: "Refresh the emissions fault memories and readiness in the active workbench. Returns scan time, source, connection identifier, per-ECU findings and coverage.",
            transport: .inbox, readOnlyHint: true, idempotentHint: false,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_show_code_explanation",
            description: "Attach a structured explanation to an observed code and ECU in the specified diagnostic session. The workbench shows the author and includes the explanation in exports.",
            transport: .inbox, readOnlyHint: false, idempotentHint: false,
            schemaJSON: #"{"type":"object","properties":{"session":{"type":"string","format":"uuid"},"code":{"type":"string","pattern":"^[PBCU][0-3][0-9A-F]{3}$"},"ecu":{"type":"string","minLength":1,"maxLength":32},"summary":{"type":"string","minLength":1,"maxLength":2000},"severity":{"type":"string","minLength":1,"maxLength":2000},"drivingAdvice":{"type":"string","minLength":1,"maxLength":2000},"vehicleNotes":{"type":"string","minLength":1,"maxLength":2000},"confidence":{"type":"string","minLength":1,"maxLength":2000},"possibleCauses":{"type":"array","maxItems":12,"items":{"type":"string","minLength":1,"maxLength":2000}},"nextChecks":{"type":"array","maxItems":12,"items":{"type":"string","minLength":1,"maxLength":2000}}},"required":["session","code","ecu","summary","severity","drivingAdvice","possibleCauses","nextChecks"],"additionalProperties":false}"#,
            allowedKeys: ["session","code","ecu","summary","severity","drivingAdvice","possibleCauses","nextChecks","vehicleNotes","confidence"],
            requiredKeys: ["session","code","ecu","summary","severity","drivingAdvice","possibleCauses","nextChecks"]
        ),

        // 7 typed Profile Analyst tools (routed via request inbox — never raw commands)
        AgentToolSpec(
            name: "vector_profile_fingerprint",
            description: "Read the current vehicle fingerprint (make VIN prefix, discovered control modules with part/hardware/software versions, coverage counts, and matched or mismatched profile status).",
            transport: .inbox, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#,
            allowedKeys: [], requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_discovery_results",
            description: "Read deterministic read-only UDS/KWP record discovery logs (responding DIDs, payload lengths, changing byte indices, min/max per byte, and recent timestamped hex samples).",
            transport: .inbox, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "module_request": { "type": "string", "description": "Optional 11-bit CAN request ID in hex (0700-07FF), e.g. 07E0." },
                "only_changing": { "type": "boolean", "description": "When true, return only records whose bytes changed across samples." },
                "limit": { "type": "integer", "minimum": 1, "maximum": 200, "description": "Maximum number of records to return." }
              },
              "additionalProperties": false
            }
            """#,
            allowedKeys: ["module_request", "only_changing", "limit"],
            requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_request_sweep",
            description: "Request a bounded, rate-limited, read-only record sweep (service 0x22 or 0x21) on one control module. Maximum 256 identifiers per request.",
            transport: .inbox, readOnlyHint: true, idempotentHint: false,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "module_request": { "type": "string", "description": "11-bit CAN request ID in hex (0700-07FF, not 07DF), e.g. 07E0." },
                "start_did": { "type": "string", "description": "Start record identifier in hex (4 hex digits for service 22, 2 for service 21)." },
                "end_did": { "type": "string", "description": "End record identifier in hex (inclusive; span max 256 records)." },
                "service": { "type": "string", "enum": ["22", "21"], "description": "Read service: 22 (UDS ReadDataByIdentifier) or 21 (KWP2000 local ID)." },
                "samples_per_did": { "type": "integer", "minimum": 1, "maximum": 5, "description": "Number of reads per responding record to detect changing bytes." }
              },
              "required": ["module_request", "start_did", "end_did"],
              "additionalProperties": false
            }
            """#,
            allowedKeys: ["module_request", "start_did", "end_did", "service", "samples_per_did"],
            requiredKeys: ["module_request", "start_did", "end_did"]
        ),
        AgentToolSpec(
            name: "vector_request_stimulus",
            description: "Request an inline user stimulus prompt (e.g. 'Hold 2500 rpm', 'Press the brake', 'Switch on the headlights') with a marked capture window across candidate DIDs.",
            transport: .inbox, readOnlyHint: true, idempotentHint: false,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "prompt": { "type": "string", "description": "Clear, safe instruction for the user (3-180 characters)." },
                "module_request": { "type": "string", "description": "11-bit CAN request ID in hex (0700-07FF), e.g. 07E0." },
                "dids": { "type": "array", "items": { "type": "string" }, "minItems": 1, "maxItems": 8, "description": "1 to 8 candidate hex record IDs to sample before, during, and after the stimulus." },
                "duration_seconds": { "type": "integer", "minimum": 2, "maximum": 30, "description": "Stimulus hold duration in seconds (default 6)." },
                "expected_direction": { "type": "string", "enum": ["increase", "decrease", "toggle", "change"], "description": "Expected signal reaction." }
              },
              "required": ["prompt", "module_request", "dids"],
              "additionalProperties": false
            }
            """#,
            allowedKeys: ["prompt", "module_request", "dids", "duration_seconds", "expected_direction"],
            requiredKeys: ["prompt", "module_request", "dids"]
        ),
        AgentToolSpec(
            name: "vector_submit_draft",
            description: "Submit a declarative definition draft (parameter with optional bitfield/enumeration, or write-side draft when opted-in) with evidence. OBDVektor immediately validates read parameters against live samples and returns confidence and trust level.",
            transport: .inbox, readOnlyHint: false, idempotentHint: false,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "kind": { "type": "string", "enum": ["parameter", "actuator", "routine", "coding", "security"], "description": "Definition kind (default parameter)." },
                "module_request": { "type": "string", "description": "11-bit CAN request ID in hex (0700-07FF)." },
                "id": { "type": "string", "description": "Stable slug identifier (letters, digits, hyphen, dot)." },
                "name_en": { "type": "string", "description": "English display label." },
                "name_de": { "type": "string", "description": "Optional German display label." },
                "did": { "type": "string", "description": "Record identifier in hex (1 or 2 bytes for parameter; 2 bytes for actuator/coding)." },
                "rid": { "type": "string", "description": "Routine identifier in hex (2 bytes for routine)." },
                "offset": { "type": "integer", "minimum": 0, "maximum": 255 },
                "length": { "type": "integer", "minimum": 1, "maximum": 4 },
                "little_endian": { "type": "boolean" },
                "bit_offset": { "type": "integer", "minimum": 0, "maximum": 31 },
                "bit_length": { "type": "integer", "minimum": 1, "maximum": 32 },
                "signed": { "type": "boolean" },
                "scale": { "type": "number" },
                "bias": { "type": "number" },
                "unit": { "type": "string" },
                "decimals": { "type": "integer", "minimum": 0, "maximum": 6 },
                "text": { "type": "boolean" },
                "values": { "type": "object", "additionalProperties": { "type": "string" }, "description": "Enumeration map from integer string key to label." },
                "reference_pid": { "type": "string", "description": "Optional OBD-II PID hex (e.g. 0C) or UDS DID (e.g. F40C) to correlate against." },
                "stimulus_id": { "type": "string", "description": "Optional UUID of a completed stimulus window." },
                "expected_min": { "type": "number" },
                "expected_max": { "type": "number" },
                "state": { "type": "string", "description": "Actuator control state bytes in hex." },
                "seconds": { "type": "integer", "minimum": 1, "maximum": 30 },
                "parameters": { "type": "string", "description": "Optional routine parameters in hex." },
                "results": { "type": "boolean" },
                "extended_session": { "type": "boolean" },
                "security": { "type": "boolean" },
                "security_level": { "type": "integer", "minimum": 1, "maximum": 127 },
                "security_algorithm": { "type": "string", "enum": ["add", "xor"] },
                "security_constant": { "type": "string" },
                "source": { "type": "string", "description": "Summary of evidence or derivation." },
                "cited_source": { "type": "string", "description": "An http(s) URL of a page that documents this exact identifier for this module. Required for write-side drafts unless experimental discovery is enabled. The user is shown the URL and told it has not been checked. Do not invent one." },
                "notes": { "type": "string" }
              },
              "required": ["module_request", "id", "name_en"],
              "additionalProperties": false
            }
            """#,
            allowedKeys: [
                "kind", "module_request", "id", "name_en", "name_de", "did", "rid",
                "offset", "length", "little_endian", "bit_offset", "bit_length", "signed",
                "scale", "bias", "unit", "decimals", "text", "values", "reference_pid",
                "stimulus_id", "expected_min", "expected_max", "state", "seconds",
                "parameters", "results", "extended_session", "security",
                "security_level", "security_algorithm", "security_constant",
                "source", "cited_source", "notes"
            ],
            requiredKeys: ["module_request", "id", "name_en"]
        ),
        AgentToolSpec(
            name: "vector_knowledge_lookup",
            description: "Query OBDVektor's offline diagnostic knowledge base for manufacturer conventions, OVMS candidate records, and definition authoring rules.",
            transport: .inbox, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "query": { "type": "string", "description": "Make, model, or keyword to search." },
                "module_request": { "type": "string", "description": "Optional 11-bit CAN request ID in hex (e.g. 07E4) to list known OVMS records at that address." },
                "vin_prefix": { "type": "string", "description": "Optional 3-character VIN WMI prefix." }
              },
              "additionalProperties": false
            }
            """#,
            allowedKeys: ["query", "module_request", "vin_prefix"],
            requiredKeys: []
        ),
        AgentToolSpec(
            name: "vector_list_candidates",
            description: "List current draft candidates in the Profile Builder along with their trust levels, validation confidence scores, and review decisions.",
            transport: .inbox, readOnlyHint: true, idempotentHint: true,
            schemaJSON: #"""
            {
              "type": "object",
              "properties": {
                "module_request": { "type": "string", "description": "Optional 11-bit CAN request ID filter." },
                "decision": { "type": "string", "enum": ["pending", "accepted", "rejected"] }
              },
              "additionalProperties": false
            }
            """#,
            allowedKeys: ["module_request", "decision"],
            requiredKeys: []
        )
    ]

    public static func spec(named name: String) -> AgentToolSpec? {
        all.first { $0.name == name }
    }

    private static func isASCIIHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    static func validDTC(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 5 && [80, 66, 67, 85].contains(bytes[0])
            && (48...51).contains(bytes[1]) && bytes.dropFirst(2).allSatisfy(isASCIIHex)
    }

    /// Strict typed argument validation executed before any request reaches the inbox.
    /// Returns an error string on violation, or nil when valid.
    public static func validate(tool name: String, arguments: [String: Any]) -> String? {
        guard let spec = spec(named: name) else { return "Unknown tool." }
        for key in arguments.keys where !spec.allowedKeys.contains(key) {
            return "Unexpected argument '\(key)'."
        }
        for key in spec.requiredKeys where arguments[key] == nil {
            return "Missing required argument '\(key)'."
        }
        if spec.transport == .passiveSnapshot {
            return arguments.isEmpty ? nil : "This read-only snapshot tool accepts no arguments."
        }

        func validHex(_ value: Any?, byteLengths: ClosedRange<Int>) -> [UInt8]? {
            guard let text = value as? String else { return nil }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
                .filter { !$0.isWhitespace }
            guard clean.count.isMultiple(of: 2), clean.allSatisfy(\.isHexDigit) else { return nil }
            let byteCount = clean.count / 2
            guard byteLengths.contains(byteCount) else { return nil }
            var out: [UInt8] = []
            var idx = clean.startIndex
            while idx < clean.endIndex {
                let end = clean.index(idx, offsetBy: 2)
                guard let byte = UInt8(clean[idx..<end], radix: 16) else { return nil }
                out.append(byte)
                idx = end
            }
            return out
        }

        func validModuleRequest(_ value: Any?) -> UInt16? {
            guard let text = value as? String else { return nil }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            guard (3...4).contains(clean.count), clean.allSatisfy(\.isHexDigit),
                  let word = UInt16(clean, radix: 16),
                  (0x700...0x7FF).contains(word), word != 0x7DF else { return nil }
            return word
        }

        func validInt(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
            guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            let d = num.doubleValue
            guard let i = Int(exactly: d), range.contains(i) else { return nil }
            return i
        }

        switch name {
        case "vector_clear_emissions":
            for key in ["session", "ticket"] {
                guard let text = arguments[key] as? String, text.utf8.count == 36, UUID(uuidString: text) != nil else {
                    return "Supply the session and emissions-clear ticket from vector_status."
                }
            }
            return nil
        case "vector_scan_faults": return nil
        case "vector_read_sensors":
            guard let pids = arguments["pids"] as? [String], (1...8).contains(pids.count),
                  pids.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy(isASCIIHex) }),
                  Set(pids.map { $0.uppercased() }).count == pids.count else {
                return "Supply one to eight distinct two-digit hexadecimal PIDs."
            }
            return nil
        case "vector_show_code_explanation":
            guard let session = arguments["session"] as? String, UUID(uuidString: session) != nil,
                  let code = arguments["code"] as? String, validDTC(code),
                  let ecu = arguments["ecu"] as? String, (1...32).contains(ecu.utf8.count) else {
                return "Supply the session UUID, code and ECU returned by the scan."
            }
            func validText(_ value: String) -> Bool {
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 2000
                    && !value.unicodeScalars.contains { $0.value < 32 && ![9, 10, 13].contains($0.value) }
            }
            for key in ["summary", "severity", "drivingAdvice"] {
                guard let value = arguments[key] as? String, validText(value) else { return "Invalid explanation text." }
            }
            for key in ["vehicleNotes", "confidence"] where arguments[key] != nil {
                guard let value = arguments[key] as? String, validText(value) else { return "Invalid explanation context." }
            }
            for key in ["possibleCauses", "nextChecks"] {
                guard let values = arguments[key] as? [String], values.count <= 12, values.allSatisfy(validText) else { return "Invalid explanation list." }
            }
            return nil
        case "vector_profile_fingerprint":
            return nil

        case "vector_discovery_results":
            if let mod = arguments["module_request"], validModuleRequest(mod) == nil {
                return "module_request must be a diagnostic CAN ID in 0700-07FF (not 07DF)."
            }
            if let changing = arguments["only_changing"], !(changing is Bool) {
                return "only_changing must be a boolean."
            }
            if let limit = arguments["limit"], validInt(limit, in: 1...200) == nil {
                return "limit must be an integer between 1 and 200."
            }
            return nil

        case "vector_request_sweep":
            guard validModuleRequest(arguments["module_request"]) != nil else {
                return "module_request must be a diagnostic CAN ID in 0700-07FF (not 07DF)."
            }
            let service = (arguments["service"] as? String) ?? "22"
            guard service == "22" || service == "21" else { return "service must be '22' or '21'." }
            let expectedBytes = service == "21" ? 1...1 : 2...2
            guard let startBytes = validHex(arguments["start_did"], byteLengths: expectedBytes),
                  let endBytes = validHex(arguments["end_did"], byteLengths: expectedBytes) else {
                return "start_did and end_did must be valid hex identifiers for service \(service)."
            }
            let startVal: UInt16 = startBytes.count == 2 ? (UInt16(startBytes[0]) << 8 | UInt16(startBytes[1])) : UInt16(startBytes[0])
            let endVal: UInt16 = endBytes.count == 2 ? (UInt16(endBytes[0]) << 8 | UInt16(endBytes[1])) : UInt16(endBytes[0])
            let span = Int(max(startVal, endVal)) - Int(min(startVal, endVal)) + 1
            guard span <= 256 else { return "Sweep span \(span) exceeds maximum of 256 identifiers." }
            if let samples = arguments["samples_per_did"], validInt(samples, in: 1...5) == nil {
                return "samples_per_did must be an integer between 1 and 5."
            }
            return nil

        case "vector_request_stimulus":
            guard let prompt = arguments["prompt"] as? String else { return "prompt must be a string." }
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (3...180).contains(trimmed.count) else { return "prompt must be 3 to 180 characters." }
            guard validModuleRequest(arguments["module_request"]) != nil else {
                return "module_request must be a diagnostic CAN ID in 0700-07FF."
            }
            guard let dids = arguments["dids"] as? [String], (1...8).contains(dids.count),
                  dids.allSatisfy({ validHex($0, byteLengths: 1...2) != nil }) else {
                return "dids must be an array of 1 to 8 valid 1- or 2-byte hex identifiers."
            }
            if let duration = arguments["duration_seconds"], validInt(duration, in: 2...30) == nil {
                return "duration_seconds must be an integer between 2 and 30."
            }
            if let dir = arguments["expected_direction"] {
                guard let dirStr = dir as? String, ["increase", "decrease", "toggle", "change"].contains(dirStr) else {
                    return "expected_direction must be increase, decrease, toggle, or change."
                }
            }
            return nil

        case "vector_submit_draft":
            guard validModuleRequest(arguments["module_request"]) != nil else {
                return "module_request must be a diagnostic CAN ID in 0700-07FF."
            }
            guard let id = arguments["id"] as? String, !id.isEmpty, id.count <= 64,
                  id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                return "id must be a non-empty slug up to 64 characters."
            }
            guard let nameEN = arguments["name_en"] as? String, !nameEN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, nameEN.count <= 120 else {
                return "name_en must be a non-empty string up to 120 characters."
            }
            let kind = (arguments["kind"] as? String) ?? "parameter"
            guard ["parameter", "actuator", "routine", "coding", "security"].contains(kind) else {
                return "kind must be parameter, actuator, routine, coding, or security."
            }
            if let cited = arguments["cited_source"] {
                // A citation the user cannot open is not a citation.
                guard let text = cited as? String, text.utf8.count <= 300, let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                      let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
                      let host = components.host, host.contains("."), !host.hasPrefix(".") else {
                    return "cited_source must be an http(s) URL of at most 300 characters."
                }
            }
            switch kind {
            case "parameter":
                guard validHex(arguments["did"], byteLengths: 1...2) != nil else { return "parameter draft requires a 1- or 2-byte hex did." }
                if let off = arguments["offset"], validInt(off, in: 0...255) == nil { return "offset must be 0..255." }
                let len = (arguments["length"].flatMap { validInt($0, in: 1...4) }) ?? 1
                if arguments["length"] != nil && validInt(arguments["length"], in: 1...4) == nil { return "length must be 1..4." }
                if arguments["bit_offset"] != nil || arguments["bit_length"] != nil {
                    guard let bo = arguments["bit_offset"].flatMap({ validInt($0, in: 0...31) }) ?? (arguments["bit_offset"] == nil ? 0 : nil),
                          let bl = arguments["bit_length"].flatMap({ validInt($0, in: 1...32) }) ?? (arguments["bit_length"] == nil ? 1 : nil),
                          bo + bl <= len * 8 else { return "bit_offset and bit_length exceed byte length." }
                }
            case "actuator":
                guard validHex(arguments["did"], byteLengths: 2...2) != nil else { return "actuator draft requires a 2-byte hex did." }
                guard validHex(arguments["state"], byteLengths: 1...16) != nil else { return "actuator draft requires hex state (1-16 bytes)." }
                guard validInt(arguments["seconds"], in: 1...30) != nil else { return "actuator draft requires seconds (1..30)." }
            case "routine":
                guard validHex(arguments["rid"], byteLengths: 2...2) != nil else { return "routine draft requires a 2-byte hex rid." }
                if let params = arguments["parameters"], !(params as? String ?? "").isEmpty, validHex(params, byteLengths: 1...32) == nil {
                    return "routine parameters must be valid hex up to 32 bytes."
                }
            case "coding":
                guard validHex(arguments["did"], byteLengths: 2...2) != nil else { return "coding draft requires a 2-byte hex did." }
            case "security":
                guard validInt(arguments["security_level"], in: 1...127) != nil else { return "security draft requires security_level (1..127)." }
                guard let alg = arguments["security_algorithm"] as? String, ["add", "xor"].contains(alg) else {
                    return "security_algorithm must be 'add' or 'xor'."
                }
                guard validHex(arguments["security_constant"], byteLengths: 1...16) != nil else {
                    return "security_constant must be valid hex (1-16 bytes)."
                }
            default: break
            }
            return nil

        case "vector_knowledge_lookup":
            if let q = arguments["query"], !(q is String) || (q as? String ?? "").count > 120 { return "query must be a string up to 120 chars." }
            if let mod = arguments["module_request"], validModuleRequest(mod) == nil { return "module_request must be 0700-07FF." }
            if let vin = arguments["vin_prefix"], !(vin is String) || (vin as? String ?? "").count > 17 { return "vin_prefix must be a string." }
            return nil

        case "vector_list_candidates":
            if let mod = arguments["module_request"], validModuleRequest(mod) == nil { return "module_request must be 0700-07FF." }
            if let dec = arguments["decision"] {
                guard let s = dec as? String, ["pending", "accepted", "rejected"].contains(s) else {
                    return "decision must be pending, accepted, or rejected."
                }
            }
            return nil

        default:
            return "Unknown tool."
        }
    }

    public static func toAgentJSON(_ value: Any) -> AgentJSON {
        if value is NSNull { return .null }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return .number(number.doubleValue)
        }
        if let text = value as? String { return .string(text) }
        if let dict = value as? [String: Any] {
            return .object(dict.mapValues(toAgentJSON))
        }
        if let array = value as? [Any] {
            return .array(array.map(toAgentJSON))
        }
        return .null
    }
}
