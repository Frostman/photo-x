// testflight-group.swift — add an uploaded TestFlight build to a beta group
// through the App Store Connect API. Built and run by testflight-group.sh,
// which passes the API key from ~/.asc/config as ASC_KEY_ID, ASC_ISSUER_ID
// and ASC_KEY_PATH.
//
//   testflight-group <bundle-id> <build-number> <group-name> <wait-minutes>
//
// Waits until App Store Connect has processed the build (polls every 30 s,
// up to <wait-minutes>), then adds it to the group (retrying up to 60 min
// while App Store Connect doesn't know the just-processed build yet). A group that already
// gets every build automatically is left alone. Only internal groups are
// accepted: builds could go to external testers, but that's a manual step
// in App Store Connect (it starts Beta App Review), never this tool.
// Warns when the group has no testers.
// Nothing is kept on disk: an ephemeral URL session, no cache. Output goes
// to the terminal; App Store Connect error details are passed through and
// can name resource IDs, so don't paste them anywhere public.
import CryptoKit
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    /// 3: the build itself is unusable (rejected or expired) and needs a new
    /// upload; 1: anything else.
    var exitCode: Int32 = 1
}

/// Network blips, rate limits and server errors while waiting; retried until
/// the deadline.
struct Transient: Error, CustomStringConvertible { let description: String }

let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 120
    return URLSession(configuration: configuration)
}()

/// Runs `body`, retrying `Transient` errors every 30 s until `deadline`.
func retrying<T>(until deadline: Date, _ body: () async throws -> T) async throws -> T {
    while true {
        do {
            return try await body()
        } catch let error as Transient {
            guard Date() < deadline else { throw Failure(description: error.description) }
            print("[testflight-group] \(error); retrying in 30 s")
            try await Task.sleep(for: .seconds(30))
        }
    }
}

func env(_ name: String) throws -> String {
    guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else {
        throw Failure(description: "\(name) not set")
    }
    return value
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

struct Client {
    let keyID: String
    let issuer: String
    let key: P256.Signing.PrivateKey

    /// A fresh 10-minute token per request, so long waits never outlive one.
    func token() throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1",
        ])
        let input = base64URL(header) + "." + base64URL(claims)
        let signature = try key.signature(for: Data(input.utf8))
        return input + "." + base64URL(signature.rawRepresentation)
    }

    func call(_ method: String, _ path: String, query: [String: String] = [:],
              body: [String: Any]? = nil) async throws -> (status: Int, json: [String: Any]) {
        var parts = URLComponents(string: "https://api.appstoreconnect.apple.com/v1/" + path)!
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Transient(description: "\(method) \(path.split(separator: "/").first ?? ""): \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (status, json)
    }

    /// GET that must succeed; returns the `data` array.
    func list(_ path: String, query: [String: String]) async throws -> [[String: Any]] {
        let (status, json) = try await call("GET", path, query: query)
        guard status == 200 else {
            let message = "GET \(path.split(separator: "/").first ?? "") failed: \(apiError(status, json))"
            if status == 429 || status >= 500 { throw Transient(description: message) }
            throw Failure(description: message)
        }
        return json["data"] as? [[String: Any]] ?? []
    }
}

func apiError(_ status: Int, _ json: [String: Any]) -> String {
    let first = (json["errors"] as? [[String: Any]])?.first
    let detail = first?["detail"] as? String ?? first?["title"] as? String ?? "no details"
    return "HTTP \(status): \(detail)"
}

func attributes(_ item: [String: Any]) -> [String: Any] { item["attributes"] as? [String: Any] ?? [:] }

func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 4, let waitMinutes = Int(args[3]), waitMinutes >= 0 else {
        throw Failure(description: "usage: testflight-group <bundle-id> <build-number> <group-name> <wait-minutes>")
    }
    let (bundleID, buildNumber, groupName) = (args[0], args[1], args[2])

    let pem = try String(contentsOfFile: try env("ASC_KEY_PATH"), encoding: .utf8)
    let client = Client(keyID: try env("ASC_KEY_ID"), issuer: try env("ASC_ISSUER_ID"),
                        key: try P256.Signing.PrivateKey(pemRepresentation: pem))

    // Lookups retry for at least 5 minutes, the wait for processing for
    // <wait-minutes>.
    let deadline = Date().addingTimeInterval(Double(waitMinutes) * 60)
    let lookupDeadline = max(deadline, Date().addingTimeInterval(300))

    let apps = try await retrying(until: lookupDeadline) {
        try await client.list("apps", query: ["filter[bundleId]": bundleID, "fields[apps]": "bundleId"])
    }
    guard let app = apps.first(where: { attributes($0)["bundleId"] as? String == bundleID }),
          let appID = app["id"] as? String else {
        throw Failure(description: "no App Store Connect app with bundle ID \(bundleID)")
    }

    let groups = try await retrying(until: lookupDeadline) {
        try await client.list("apps/\(appID)/betaGroups", query: [
            "limit": "200", "fields[betaGroups]": "name,isInternalGroup,hasAccessToAllBuilds",
        ])
    }
    let matches = groups.filter { attributes($0)["name"] as? String == groupName }
    guard matches.count <= 1 else {
        throw Failure(description: "\(matches.count) TestFlight groups are named \"\(groupName)\"; rename one")
    }
    guard let group = matches.first, let groupID = group["id"] as? String else {
        let names = groups.compactMap { attributes($0)["name"] as? String }.sorted()
        throw Failure(description: "no TestFlight group named \"\(groupName)\" (groups: \(names.joined(separator: ", ")))")
    }
    switch attributes(group)["isInternalGroup"] as? Bool {
    case true?: break
    case false?:
        throw Failure(description: "\"\(groupName)\" is an external group; external testing is set up by hand in App Store Connect, not by this tool")
    case nil:
        throw Failure(description: "App Store Connect didn't say whether \"\(groupName)\" is internal")
    }

    // A group without testers takes the build silently and nobody sees it.
    // Only warns (the owner may add testers later), before the wait and
    // again at the end, where it can't scroll away.
    var testerWarning: String?
    let reply = try? await client.call("GET", "betaGroups/\(groupID)/betaTesters",
                                       query: ["limit": "1", "fields[betaTesters]": "state"])
    if let reply, reply.status == 200,
       let total = ((reply.json["meta"] as? [String: Any])?["paging"] as? [String: Any])?["total"] as? Int
           ?? (reply.json["data"] as? [Any])?.count {
        if total == 0 {
            testerWarning = "warning: TestFlight group \"\(groupName)\" has no testers, so nobody will see"
                + " this build; add testers in App Store Connect (TestFlight → \(groupName) → Testers)"
        }
    } else {
        testerWarning = "warning: couldn't count the testers in \"\(groupName)\"; check it has some"
    }
    if let testerWarning { print("[testflight-group] \(testerWarning)") }
    defer { if let testerWarning { print("[testflight-group] \(testerWarning)") } }

    // Wait for processing.
    var buildID: String?
    var lastState = ""
    while true {
        let builds = try await retrying(until: deadline) {
            try await client.list("builds", query: [
                "filter[app]": appID, "filter[version]": buildNumber,
                "filter[preReleaseVersion.platform]": "IOS",
                "fields[builds]": "version,processingState,expired", "limit": "10",
            ]).filter { attributes($0)["version"] as? String == buildNumber }
        }
        guard builds.count <= 1 else {
            throw Failure(description: "\(builds.count) iOS builds numbered \(buildNumber); add it by hand in App Store Connect")
        }
        if let build = builds.first {
            let state = attributes(build)["processingState"] as? String ?? "?"
            if attributes(build)["expired"] as? Bool == true {
                throw Failure(description: "build \(buildNumber) has expired", exitCode: 3)
            }
            if state == "VALID" { buildID = build["id"] as? String; break }
            if state == "FAILED" || state == "INVALID" {
                throw Failure(description: "App Store Connect rejected build \(buildNumber) (\(state)); see the email from App Store Connect", exitCode: 3)
            }
            lastState = state
        } else {
            lastState = "not listed yet"
        }
        guard Date() < deadline else {
            throw Failure(description: "build \(buildNumber) still \(lastState.lowercased()) after \(waitMinutes) min")
        }
        print("[testflight-group] build \(buildNumber): \(lastState.lowercased()); checking again in 30 s")
        try await Task.sleep(for: .seconds(30))
    }
    guard let buildID else { throw Failure(description: "build \(buildNumber) has no ID") }

    if attributes(group)["hasAccessToAllBuilds"] as? Bool == true {
        print("[testflight-group] build \(buildNumber) is processed; group \"\(groupName)\" gets every build automatically")
        return
    }
    // Adding a build that's already in the group is harmless, so a retry is safe.
    // Right after processing, App Store Connect can answer 404 ("no resource of
    // type 'builds'") for a while although it just listed the build as valid
    // (15 and 55 min seen): that's a wait too. Any other 404 (a group gone)
    // fails at once.
    try await retrying(until: Date().addingTimeInterval(3600)) {
        let (status, json) = try await client.call("POST", "betaGroups/\(groupID)/relationships/builds",
                                                   body: ["data": [["type": "builds", "id": buildID]]])
        guard status == 204 || status == 200 else {
            let message = "adding build \(buildNumber) to \"\(groupName)\" failed: \(apiError(status, json))"
            let buildNotFoundYet = status == 404 && apiError(status, json).contains("'builds'")
            if buildNotFoundYet || status == 429 || status >= 500 { throw Transient(description: message) }
            throw Failure(description: message)
        }
    }
    print("[testflight-group] build \(buildNumber) added to TestFlight group \"\(groupName)\"")
}

setvbuf(stdout, nil, _IOLBF, 0)   // progress shows even when redirected
do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("[testflight-group] \(error)\n".utf8))
    exit((error as? Failure)?.exitCode ?? 1)
}
