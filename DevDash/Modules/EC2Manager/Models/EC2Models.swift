//
//  EC2Models.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import Foundation

// MARK: - SSH Configuration

struct SSHConfig: Codable, Hashable {
    var username: String
    var keyPath: String
    var customOptions: String

    init(username: String = "ubuntu", keyPath: String = "", customOptions: String = "") {
        self.username = username
        self.keyPath = keyPath
        self.customOptions = customOptions
    }
}

// MARK: - SSH Tunnel

struct SSHTunnel: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var localPort: Int
    var remoteHost: String
    var remotePort: Int
    var bastionInstanceId: UUID

    init(id: UUID = UUID(), name: String, localPort: Int, remoteHost: String, remotePort: Int, bastionInstanceId: UUID) {
        self.id = id
        self.name = name
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.bastionInstanceId = bastionInstanceId
    }
}

// MARK: - EC2 Instance

struct EC2Instance: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var instanceId: String
    var lastKnownIP: String?
    var lastFetched: Date?
    var fetchError: String?
    var sshConfig: SSHConfig?

    init(id: UUID = UUID(), name: String, instanceId: String, lastKnownIP: String? = nil, lastFetched: Date? = nil, fetchError: String? = nil, sshConfig: SSHConfig? = nil) {
        self.id = id
        self.name = name
        self.instanceId = instanceId
        self.lastKnownIP = lastKnownIP
        self.lastFetched = lastFetched
        self.fetchError = fetchError
        self.sshConfig = sshConfig
    }
}

// MARK: - Instance Group

struct InstanceGroup: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var region: String
    var awsProfile: String
    var instances: [EC2Instance]
    var sshConfig: SSHConfig?
    var tunnels: [SSHTunnel]

    init(id: UUID = UUID(), name: String, region: String, awsProfile: String, instances: [EC2Instance] = [], sshConfig: SSHConfig? = nil, tunnels: [SSHTunnel] = []) {
        self.id = id
        self.name = name
        self.region = region
        self.awsProfile = awsProfile
        self.instances = instances
        self.sshConfig = sshConfig
        self.tunnels = tunnels
    }

    // Custom decoding for backward compatibility
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        region = try container.decode(String.self, forKey: .region)
        awsProfile = try container.decode(String.self, forKey: .awsProfile)
        instances = try container.decode([EC2Instance].self, forKey: .instances)
        // Optional fields for backward compatibility
        sshConfig = try container.decodeIfPresent(SSHConfig.self, forKey: .sshConfig)
        tunnels = try container.decodeIfPresent([SSHTunnel].self, forKey: .tunnels) ?? []
    }
}

// MARK: - SSH config safety

extension SSHConfig {
    /// Options that make ssh run a local command or load another config. A shared group file must not carry them.
    static let blockedOptions = ["proxycommand", "localcommand", "permitlocalcommand", "knownhostscommand",
                                 "remotecommand", "include", "match"]

    /// nil when safe to use. These values end up on an ssh command line, and for the terminal and tunnels
    /// inside a shell command, so they must not be able to add options or shell code.
    var problem: String? {
        if username.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$"#, options: .regularExpression) == nil {
            return "Username \"\(username)\" is not a valid Linux user name."
        }
        if keyPath.rangeOfCharacter(from: CharacterSet(charactersIn: "\"`$\\\n\r")) != nil {
            return "SSH key path contains characters that are not allowed (\" ` $ \\ or a line break)."
        }
        if customOptions.rangeOfCharacter(from: CharacterSet(charactersIn: ";&|`$()<>\"'\\\n\r")) != nil {
            return "Custom options contain shell characters that are not allowed."
        }
        let lower = customOptions.lowercased()
        if let bad = Self.blockedOptions.first(where: { lower.contains($0) }) {
            return "Custom option \"\(bad)\" is not allowed: it can run commands on this Mac."
        }
        if customOptions.split(separator: " ").contains(where: { $0.hasPrefix("-F") }) {
            return "Custom option -F (another ssh config file) is not allowed."
        }
        return nil
    }
}

extension InstanceGroup {
    /// The first unsafe SSH setting in the group or its instances.
    var sshProblem: String? {
        if let p = sshConfig?.problem { return "\(name): \(p)" }
        for i in instances { if let p = i.sshConfig?.problem { return "\(name) / \(i.name): \(p)" } }
        return nil
    }
}
