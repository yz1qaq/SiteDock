import Foundation

/// A detection is reproducible from disk alone. User edits live in a separate record.
public struct Detection: Codable, Equatable, Sendable {
    public var path: String
    public var title: String
    public var framework: String
    public var command: String
    public var port: Int?
    public var reason: String
    public var modified: Date?
    public var isStatic: Bool
    public var suggestedBackend: String?
    public var stopCommand: String
    public var entryPath: String

    public init(path: String, title: String, framework: String, command: String, port: Int? = nil,
                reason: String = "", modified: Date? = nil, isStatic: Bool = false,
                stopCommand: String = "", entryPath: String = "/") {
        self.path = path
        self.title = title
        self.framework = framework
        self.command = command
        self.port = port
        self.reason = reason
        self.modified = modified
        self.isStatic = isStatic
        self.stopCommand = stopCommand
        self.entryPath = entryPath
    }
}

public struct ScanReport: Sendable {
    public var projects: [Detection]
    public var visited: Int
    public var unreadable: Int
    public var limited: Bool
    public init(projects: [Detection] = [], visited: Int = 0, unreadable: Int = 0, limited: Bool = false) {
        self.projects = projects
        self.visited = visited
        self.unreadable = unreadable
        self.limited = limited
    }
}

public enum RunStatus: Equatable, Sendable {
    case idle
    case starting
    case running(URL)
    case stopping
    case failed(String)
}

/// Optional, explicitly configured foreground HTTP service needed by a web UI.
public struct Backend: Codable, Equatable, Sendable {
    public var command: String
    public var port: Int
    public init(command: String, port: Int) { self.command = command; self.port = port }
}

public struct LaunchRequest: Sendable {
    public let id: UUID
    public let path: String
    public let command: String
    public let port: Int?
    public let isStatic: Bool
    public let stopCommand: String
    public let entryPath: String
    public let backend: Backend?
    public init(id: UUID, path: String, command: String, port: Int? = nil, isStatic: Bool = false,
                stopCommand: String = "", entryPath: String = "/", backend: Backend? = nil) {
        self.backend = backend
        self.id = id
        self.path = path
        self.command = command
        self.port = port
        self.isStatic = isStatic
        self.stopCommand = stopCommand
        self.entryPath = entryPath
    }
}
