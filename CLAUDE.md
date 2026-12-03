# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

DevDash is a native macOS application built with SwiftUI for managing local development workflows. It provides:
1. **Service Management** - Start/stop local development services, view logs, track errors/warnings, handle port conflicts
2. **EC2 Management** - Fetch/cache public IPs, restart instances, health checks, SSH terminals and SSH tunnels
3. **Credentials Management** - Secure credential storage with Apple Keychain and biometric authentication
4. **AWS Vault Profiles** - Manage aws-vault profiles and cached credential sessions
5. **Resource Monitor** - System and DevDash CPU/memory/swap/network/disk metrics and top processes
6. **Storage Manager** - Disk Usage (what fills each volume, drill into folders; shares `DiskBreakdownModel` with the menu bar) and Scan & Cleanup (junk, caches, large/old and duplicate files, moved to Trash)
7. **Containers & VMs** (`docker-manager`) - Containers and images on Docker (Colima) and Apple Containers, then Lima VMs and Apple container machines
8. **Virtual Machines** (`vm-manager`) - hidden module (`showsInModuleList = false`): its VMs show inside Containers & VMs; kept for the vms.json backup
9. **Route 53 Records** - Keep selected A records pointed at EC2 IPs
10. **Settings** - Encrypted per-module backup to S3 and restore
11. **Dashboard** - Home screen with count widgets and summary panels from each module

## Development Rules

**These rules override all other considerations:**

1. **Performance First** - This app must remain lightweight with zero performance impact. Prevent memory leaks, ensure proper garbage collection, and clean up all resources (processes, tasks, observers). Profile memory usage for any significant changes.

2. **No Guessing, No Patronizing** - If you don't know or are unsure about implementation details, say so explicitly. Do not make assumptions. Ask clarifying questions before proceeding.

3. **Keep it DRY** - Eliminate code duplication. Extract shared logic to Core utilities. Reuse existing components before creating new ones.

4. **User-Friendly & Intuitive** - Design simple, clear interfaces. Provide immediate visual feedback. Make actions reversible where possible. Minimize cognitive load.

5. **Event-Driven Architecture** - Follow the established event-driven pattern (detailed below). NEVER use manual refresh triggers or polling. Let SwiftUI's reactive system handle updates automatically.

## Architecture

### Modular System
The app uses a **module-based architecture** where each feature is an independent, self-contained module:

**Module Protocol** (`Core/Models/Module.swift`):
- **DevDashModule**: Protocol defining module interface (id, name, icon, description, accentColor, sidebar/detail views)
  - Backup support: `backupFileName` and `exportForBackup() async throws -> Data` (full data, including secrets)
- **ModuleRegistry**: Singleton managing module registration and lookup
- Modules are registered in `DevDashApp.registerModules()`. Each module's `toastQueue` is attached in `ContentView`.
- `BiometricAuthManager` gates the whole window via `AuthenticationGateView`.

**Current Modules** (id in brackets):
- **ServiceManagerModule** (`service-manager`) - Service lifecycle management
- **EC2ManagerModule** (`ec2-manager`) - EC2 IPs, restart, health, SSH, tunnels
- **CredentialsManagerModule** (`credentials-manager`) - Secure credential storage
- **AWSVaultManagerModule** (`aws-vault-manager`) - aws-vault profiles
- **ResourceMonitorModule** (`resource-monitor`) - System/DevDash metrics
- **StorageManagerModule** (`storage-manager`) - Disk cleanup
- **DockerManagerModule** (`docker-manager`) - Colima / Apple Containers, containers, images
- **VMManagerModule** (`vm-manager`) - Lima VMs and Apple container machines
- **DBExplorerModule** (`db-explorer`) - SQL Server explorer: tree (databases → tables/views → columns, search across all databases), query tabs, saved queries (.sql files in `~/Library/Application Support/DevDash/Queries`), SQL editor with highlighting and autocomplete (`SQLEditor`), multi result sets, CSV/JSON export, copy as Excel/HTML table. Queries run through the bundled `dbquery` helper (`Helpers/dbquery`, Go + Microsoft's go-mssqldb), built into `Contents/Helpers/` by the "Build dbquery" Run Script phase (needs `/opt/homebrew/bin/go`; user script sandboxing is off for the app target so `go build` can reach its cache). SQL goes to the helper on stdin, the password in `DEVDASH_DB_PASSWORD`; it prints one JSON document (`DBRunOutput`). Connections in UserDefaults (`dbConnections`), passwords in the Keychain (`db.<id>`). Statements that change data ask first. Queries to the local 1433 server touch `~/.cache/dev/sql.active` for `dev idle`.
- **Route53ManagerModule** (`route53-manager`) - Selected Route 53 A records
- **SettingsModule** (`settings`) - Backup/restore; shown at the bottom of the sidebar, not in the module list

### Directory Structure
```
DevDash/
├── Core/                     # Shared infrastructure
│   ├── Models/              # Module protocol, registry, backup config/status
│   ├── Components/          # Reusable UI (buttons, forms, logs, etc.)
│   ├── Theme/              # AppTheme, typography, colors
│   ├── Utilities/          # Helpers (LogParser, StorageManager, BackupManager, etc.)
│   └── Protocols/          # Shared interfaces (OutputViewDataSource)
├── Modules/                 # Feature modules
│   ├── ServiceManager/
│   ├── EC2Manager/
│   ├── CredentialsManager/
│   ├── AWSVaultManager/
│   ├── ResourceMonitor/
│   ├── StorageManager/
│   └── DockerManager/
├── Settings/                # Settings module, backup views, storage scan settings view
├── Views/Dashboard/         # Home dashboard + 12-column grid
├── ContentView.swift        # Root navigation (module list ↔ module sidebar, dashboard when none selected)
└── DevDashApp.swift        # App entry + module registration
```

### Service Manager Module

Key components in `Modules/ServiceManager/`:

**ServiceManagerModule.swift**:
- **ServiceManagerState**: Singleton @ObservableObject managing module state, alerts, selected service
- **ServiceManagerSidebarView**: Toolbar + service list with add/edit/delete/import/export
- **ServiceManagerDetailView**: Detail pane showing selected service or empty state

**Models/ServiceModels.swift**:
- **ServiceConfig**: Codable config model (name, command, workingDir, port, env vars, check/stop/restart commands, logFile)
  - Two types: plain command, or `script` (`ScriptConfig`: a script taking start/stop/status args). Script services store their built command/stop/check, so the runtime treats both the same.
  - **ServiceDraft**: form state shared by Add and Edit. Tracking: process, port, or check command (exit 0 = running).

**Runtime/ServiceRuntime.swift**:
- **ServiceRuntime**: ObservableObject managing process lifecycle, log streaming, error/warning parsing
- Runs services as `/bin/zsh` processes with Pipe-based stdout/stderr streaming
- Ring buffer for logs with proactive trimming at maxLogLines
- `logFile` is followed with `tail -F` while the service runs (scripts that log to a file)
- Input: output that ends without a newline and goes quiet shows a prompt sheet. The answer goes to stdin.
- Passwords: every service process gets `Askpass.environment` (`Core/Utilities/Askpass.swift`). A `sudo` wrapper first on PATH adds `-A`, and `SUDO_ASKPASS`/`SSH_ASKPASS` show a macOS dialog. DevDash never sees the password.
- Real-time log parsing for errors/warnings with stack trace detection
- **Pinned services** (`ServiceConfig.pinned`): the pin button in the list adds a service to the **Controls** tab of the menu bar panel (`Views/ServiceControlsView.swift`), one card each with status and Start/Stop/Restart. It reads `ServiceManager.pinnedList`, which only publishes when a pinned service changes. It stays locked until the Touch ID login. Example: "Keep Awake" = `caffeinate -dimsu -w $PPID` (stops when DevDash quits).

**Managers/ServiceManager.swift**:
- **ServiceManager**: Data layer handling persistence (UserDefaults), import/export (JSON), CRUD operations
- Stores services in UserDefaults with key "services"

**Views/**:
- **ServiceDetailView**: Control panel with start/stop, logs, errors, warnings tabs
- **ServiceListItem**: Sidebar list item with status indicators
- **AddServiceView, EditServiceView**: Forms for service CRUD
- **JSONEditorView**: Direct JSON editing with validation

- **Secret variables** (`ServiceConfig.secretEnv`, `Core/Models/SecretRef.swift`): env name → credential title/project/field. `ServiceRuntime.runConfig` resolves them from Credentials at each start (also those of the library script it runs). Values are never stored with the service. Missing ones are written to the service log.
- **Stacks** (`Models/StackModels.swift`, `Managers/StackManager.swift`, `Views/StackViews.swift`, UserDefaults `stacks`, `stacks.up`): ordered services and engines (Colima) started in order, each awaited, stopped in reverse. A member another running stack uses is left running. The engine stops when no container is left on it. Shown at the top of the sidebar; pinned stacks show in the Controls tab above pinned services.
  - **Idle auto-stop**: per stack 15/30/60 min or never. A 5-minute timer runs only while a stack with an idle time is up (second allowed timer, see Resource Monitor). When the time is up the stack's activity script runs (library script, gets `$DEVDASH_IDLE_MIN`, `$DEVDASH_STACK`); exit 0 = still in use. Otherwise the stack stops with a notification. DB Explorer queries to localhost call `StackManager.noteActivity(port:)`.
- **Quit prompt** (`Core/Utilities/QuitPrompt.swift`): on quit DevDash lists running services with checkboxes and stops the ticked ones (20 s max) before quitting.

### Scripts Module (`Modules/Scripts/`)
- Shown as the **Scripts tab of Service Manager** (Stacks | Services | Scripts), not in the module list (`showsInModuleList = false`). It stays a module only for its backup file.
- Scripts open read-only. Edit mode has Test (`bash -n`, then a run of the unsaved text from a temp copy) and Save (syntax check first).
- Scripts live in `~/Library/Application Support/DevDash/Scripts/*.sh` (0700). `scripts.json` (0600) holds description, secret variables and `importedFrom` per script (`ScriptLibrary`).
- Every run gets `$DEVDASH_SCRIPTS` (the folder) and runs in the folder it was imported from, else home.
- Import rewrites `$(dirname "$0")` to the original folder and `source …/x.sh` to `source "$DEVDASH_SCRIPTS/x.sh"` when x is in the library.
- `ScriptLibrary.findSecrets` flags hard-coded secrets. "Move to Credentials…" saves the value as a credential and puts `$NAME` in the script (optionally in every script with the value).
- Service form: "Library" menu picks a library script. Run in the app (`ScriptRun`, live output + exit code) or in Terminal.

### Command Line (`Core/IPC/`, `Helpers/devdash/`, `Settings/Views/CommandLineSettingsView.swift`)
- `devdash` (Go, built by the "Build helpers" Run Script phase into `Contents/Helpers/devdash`) talks to the app over `~/Library/Application Support/DevDash/control.sock` (0600, peer uid checked). It starts DevDash if the socket is missing.
- Protocol: one JSON line `{"args": […], "cwd": "…"}` in; JSON lines `{"out"}` / `{"err"}` out, last `{"exit": N}`. Exit codes: 0 ok, 1 failed, 2 usage, 3 locked, 4 denied, 5 not found.
- Commands live in `ControlCommands.swift`: status, stack, service, script list/run, secret get/env. Names ignore case, spaces, `-` and `_`.
- Secrets (`SecretConsent.swift`): need DevDash unlocked, then a fresh `LAContext` Touch ID prompt naming the caller. Caller = nearest ancestor of the CLI that is not a shell (pid + start time). Approval lasts 1 hour per caller per secret. Lock clears all. `script run` of a script with secret variables needs the same approval. Processes DevDash started itself are allowed without a prompt.
- Settings › Command Line: install the `~/.local/bin/devdash` symlink, approvals with revoke, recent calls (in memory).

### Repositories Module (`Modules/Repositories/`)
- Copy of the repomanager app. UserDefaults `repositories`, scan roots in `repositories.roots` (default ~/eutech, ~/personal). Backup `repositories.json`.
- Scan walks the roots (depth 20, skips dot folders, node_modules, symlinks, doesn't enter a repo) and upserts by origin (ssh/https forms match). Clone/setup/run notes are kept.
- "Cloned" = the folder has `.git`, checked live. Branch delete never touches the current branch and warns on unmerged ones. "Move local folder to Trash" keeps the entry.
- Setup and Run are text or a linked library script (`setupScript` / `runScript`), run in Terminal in the repo folder.
- Per-repo `env` and `secretEnv` (Credentials references). Terminal runs load them from a 0600 temp file deleted after reading. The .env sheet masks secrets until Reveal; Save .env warns when git does not ignore the file. `devdash secret env <repo>` prints them.
- Cloned repos have tabs: Overview, Changes, Branches, Graph, Storage. All git work is in `Managers/GitService.swift` (argument arrays, `GIT_TERMINAL_PROMPT=0`). Network calls (fetch, pull, push, clone) only run from a button. DevDash manages the local repo only: it never deletes or rewrites anything on a remote (no push --delete, no force push).
- VPN (`VPN` in GitService.swift): hosts in `repositories.vpnHosts` (default source.iviva.com) need the service in `repositories.vpnService` (else a service named like "vpn"). Before a network call to such a host, DevDash checks the service, starts it if needed and waits up to 2 min (the user types the VPN password in its own prompt). Sidebar shield button edits it.
- Overview: top row = branch with chips and the last commit on the left, action tiles (VS Code, Finder, Terminal, Pull, Push, Fetch) on the right. Below, a full-width list (Changes, Remotes, Location, VS Code workspace, Instructions, Environment); a row opens its side panel (Changes opens the tab). `Repository.workspace`; `VSCode.workspaces` finds workspaces in the folder and its parent.
- Graph: clicking a commit opens `CommitPanel` (pushed or not, branches/tags containing it, changed files with diffs, branch from it, look around). Risky deletes confirm with `.confirmAlert(word:)`, the EC2 restart pattern.
- Keys (Repositories): Cmd-1…5 switch tabs. Cmd-F focuses the screen's search (`SearchBox(shortcut: true)`, one per screen). In a search box Up/Down/Return drive the list, Esc clears then closes. Lists use `.listKeys(move:enter:escape:space:)`: Up/Down move, Return opens, Esc closes the panel, Space toggles (Changes). Inputs use `InputField` (visible border); check boxes use `CheckBox`/`CheckRow`.
- UI pattern for this module: short summary + action tiles + a clean list; details and tasks go in a right side panel. Labelled buttons, no tooltips.
- Changes: folder tree (`ChangeNode.flatten`, single-child folders joined) with checkboxes; commits only ticked files (`add -A -- files`, `commit -- files oldPaths`). Diff against HEAD.
- Branches (`RepoBranchPanels.swift`): clean list of local branches (name, state, age), groups folded except the checked-out one. Everything else opens in a 460 pt side panel (`BranchPanel`): a branch (details, recent commits, labelled actions, inline `DeleteBox`), remote branches (list, then one branch's actions), and the toolbar tasks New Branch / Pull / Push / Fetch / Tidy Up / Protected, each with `TaskStatusView` for progress and result. Use labelled buttons (`PanelButton`, `SmallAction`), not icon-only ones: tooltips don't show reliably in this app. Deletes check for lost work (local: `rev-list <b> --not --remotes`; remote: `rev-list <ref> --not --exclude=<ref> --all`); if > 0 the branch name (bulk: "delete") must be typed.
- Graph: 100 commits by default, searchable branch picker. `GraphLayout` lanes never compacted, drawing capped at 24 lanes.
- Storage: bar by kind (code, history, loose, LFS, git internals, dependencies, build, ignored, untracked). Worktrees: history in `--git-common-dir`. "Ways to free up space" are separate buttons, each confirmed: compact, delete local branches (pick list), delete tags, forget unused remote refs, trash dependency / build folders. Other ignored files (may hold .env) are never deleted.
- Import takes a DevDash export or repomanager's `mongoexport` output. git runs with argument arrays (ShellCommand), never a shell string.

### EC2 Manager Module

Key components in `Modules/EC2Manager/`:

**EC2ManagerModule.swift**:
- **EC2ManagerState**: Singleton managing groups, selected group, instance CRUD operations
- **EC2ManagerSidebarView**: Toolbar + instance group list with add/edit/delete/import/export
- **EC2ManagerDetailView**: Detail pane for selected group

**Models/EC2Models.swift**:
- **EC2Instance**: Instance name, ID, cached IP, last fetch timestamp, fetch error, optional SSHConfig
- **InstanceGroup**: Regional grouping with AWS profile, region, instances, group SSHConfig, tunnels
- **SSHConfig / SSHTunnel**: SSH user/key/options; local port forward through a bastion instance

**Managers/InstanceGroupManager.swift**:
- Credentials come from `ProcessEnvironment.getEnvironment(withAWSProfile:region:)` (aws-vault session via `AWSVaultServerManager`)
- Runs `aws ec2 describe-instances` / stop / start / wait / describe-instance-status asynchronously (Task.detached)
- Opens SSH terminals (`TerminalLauncher`) and runs tunnels (`Runtime/TunnelRuntime.swift`)
- Tunnels outlive an app restart. `adoptRunningTunnels()` finds the `ssh -L <port>:` listener on each local port and tracks its pid (exit watched with a DispatchSource).
- Stores groups in UserDefaults with key "instanceGroups" (no default groups)

**Views/**:
- **InstanceGroupDetailView**: Table showing instance name, ID, cached IP, last fetch time, fetch button
- **AddInstanceGroupView, EditInstanceGroupView**: Group CRUD forms
- **AddInstanceView, EditInstanceView**: Instance CRUD forms
- **InstanceGroupJSONEditorView**: Direct JSON editing

### Credentials Manager Module

Key components in `Modules/CredentialsManager/`:

**CredentialsManagerModule.swift**:
- **CredentialsManagerState**: Singleton managing credentials, auth state, revealed passwords/fields
- **CredentialsManagerSidebarView**: Category filter, search bar, credential list
- **CredentialsManagerDetailView**: Detail pane for selected credential

**Models/CredentialModels.swift**:
- **Credential**: Title, category, username, password (Keychain key), custom fields, notes
- **CredentialField**: Custom field with key, value, isSecret flag
- **CredentialCategory**: Predefined categories (Databases, API Keys, SSH, etc.)

**Managers/CredentialsManager.swift**:
- Manages credential CRUD operations
- Coordinates between UserDefaults (metadata) and Keychain (secrets)
- Import/Export functionality (metadata only, no passwords)
- Search and filter logic

**Views/**:
- **CredentialDetailView**: Shows credential with reveal/hide toggles and copy buttons
- **AddCredentialView**: Form for creating new credentials with password confirmation
- **EditCredentialView**: Form for editing credentials with optional password update
- **CredentialListItem**: Sidebar item with category icon and metadata

### Route 53 Records Module (`Modules/Route53Manager/`)
- Keeps hand-picked A records (e.g. `*.v5.lucyday.io`) pointed at the right IP. Never lists or touches other records in a zone.
- **HostedZone** (name, zone ID, aws-vault profile) holds **DNSRecord**s. A record can link to an EC2 Manager instance (`InstanceLink`).
- Update flow: validate IPv4, then read the live record (`list-resource-record-sets`), then confirm old → new, then UPSERT keeping the live TTL.
  - Refuses to create missing records and does not support alias records.
- "Update from EC2" calls `InstanceGroupManager.refreshPublicIP`, which also refreshes the EC2 module's cached IP.
- UserDefaults keys "route53Zones" and "route53ChangeLog" (newest 500 entries). The backup file is `route53.json`.
- Import/export covers zones and records only. Import matches zones by zone ID and records by name. It adds and updates, never deletes.

### AWS Vault Manager Module (`Modules/AWSVaultManager/`)
- **AWSVaultManager**: profile metadata in UserDefaults key "awsVaultProfiles", aws-vault CLI integration, Keychain health check
- **AWSVaultServerManager** (`Core/Utilities/`): caches `aws-vault exec --json` sessions per profile until expiry; cleared on app quit

### Resource Monitor Module (`Modules/ResourceMonitor/`)
- **SystemMetricsMonitor**: reads CPU, memory, swap, network, disk via system APIs on a 1s timer
  - This timer is an allowed polling exception (the other is the stack idle timer, 5 min, only while a stack with an idle time is up). It only publishes when values change (`shouldPublish`).
- Two views: **Overall** (system) and **DevDash** (the app's own processes). Dashboard widgets reuse them.

### Storage Manager Module (`Modules/StorageManager/`)
- **CleanupManager**: priority-ordered scan with path dedup (system caches, junk, developer tools, trash, downloads, user folders, large/old files, duplicates via MD5)
- **SafetyDatabase** (actor): allow-list of scan/clean targets and protected paths. All deletes must pass it.
- **DirectorySizeCalculator** (actor), **FullDiskAccessManager**
- **StorageScanSettingsManager**: enabled categories, scan locations, ignore patterns, deletion mode
- SAFETY: `cleanSelected()` always moves to Trash. Permanent delete is disabled on purpose until validated.

### Docker Manager Module (`Modules/DockerManager/`)
- Two engines (`ContainerEngine`): `.docker` (Colima, `docker` CLI) and `.apple` (`container` CLI). `ContainerConfig.engine` nil means docker.
- Sidebar: Apple Containers first, then Colima. Each engine host (start/stop via `EngineRuntime`), then its Containers and Images.
- Colima: the host page creates, edits (CPUs, memory, disk) and deletes the default instance. Status comes from `colima list --json` (`ColimaInstance`).
- **DockerManager**: container configs in UserDefaults key "containers"; `ContainerRuntime` per container; images per engine.
- **ContainerScanner**: finds containers created outside DevDash and maps them to `ContainerConfig` (drops env vars that match the image defaults). "Add" adopts them without recreating.
- Delete offers "Remove from DevDash" (keeps the container) or "Delete Container" (also deletes it in the engine).
- Apple's CLI has no restart policy.

### Virtual Machines Module (`Modules/VMManager/`)
- Reads VMs live from `limactl list --json` and `container machine list --format json`. Stores nothing.
- Start, stop, delete, and open a shell in Terminal (`TerminalLauncher.open(command:)`).
- Backup `vms.json` holds each Lima VM's `lima.yaml`.

### Settings Module & Backup (`Settings/`, `Core/Utilities/BackupManager.swift`)
- Backs up each module's `exportForBackup()` data, encrypted with `FileEncryption` (AES-256-GCM, PBKDF2 key from a passphrase in Keychain)
- Uploads with `aws-vault exec {profile} -- aws s3 cp` to the configured bucket/path; restore downloads and decrypts
- Config in UserDefaults key "backupConfig", last status in "lastBackupStatus"
- New modules MUST implement `backupFileName` and `exportForBackup()`

### Dashboard (`Views/Dashboard/`)
- `DashboardView` shows when no module is selected. It uses a 12-column `DashboardGrid`.
- Row 1: count widgets. Row 2: Service, EC2 and Resource Monitor panels. Tapping one opens its module.

### Event-Driven Architecture & State Management

**CRITICAL: This pattern must be followed for all modules to prevent performance issues.**

#### The Problem We Solved

Initial implementation had severe performance issues:
- **100% CPU usage** from infinite rendering loops
- **Constant re-renders** when observing objects with frequently updating properties (logs updating 10x/second)
- **UI not updating** when nested ObservableObject changes occurred
- **Manual refresh hacks** using `listRefreshTrigger = UUID()` and `objectWillChange.send()`

#### The Solution: Lightweight State Pattern with Event Forwarding

All modules now follow this architecture:

```
┌─────────────────────────────────────────────────────────┐
│ ModuleState (ObservableObject)                          │
│ - Singleton, holds UI state                             │
│ - Forwards manager.objectWillChange to self             │
│ - Views observe this                                     │
└──────────────────┬──────────────────────────────────────┘
                   │
                   ▼
┌─────────────────────────────────────────────────────────┐
│ Manager (ObservableObject)                              │
│ - Publishes LIGHTWEIGHT list (ServiceInfo, not Runtime) │
│ - Handles CRUD, persistence, import/export              │
│ - Private full objects (with logs, processes, etc.)     │
│ - Public lightweight snapshots for UI                   │
└──────────────────┬──────────────────────────────────────┘
                   │
                   ▼
┌─────────────────────────────────────────────────────────┐
│ Runtime/Heavy Objects (ObservableObject)                │
│ - Logs, processes, frequently updating data             │
│ - NOT exposed to list views                             │
│ - Fetched on-demand via manager.getRuntime(id)          │
│ - Only detail views observe these                       │
└─────────────────────────────────────────────────────────┘
```

#### Mandatory Rules

**DO:**

1. **Use Combine forwarding for nested ObservableObjects**:
   ```swift
   @MainActor
   class ModuleState: ObservableObject {
       @Published var manager: Manager
       private var cancellables = Set<AnyCancellable>()

       private init() {
           self.manager = Manager(...)

           // REQUIRED: Forward manager changes to state
           manager.objectWillChange.sink { [weak self] _ in
               self?.objectWillChange.send()
           }
           .store(in: &cancellables)
       }
   }
   ```

2. **Separate lightweight state from heavy runtime data**:
   ```swift
   // Lightweight - safe for list views
   struct ServiceInfo: Identifiable {
       let id: UUID
       let name: String
       let isRunning: Bool
       let port: Int?
       // NO logs, NO processes, NO frequently updating data
   }

   // Manager exposes lightweight list
   @MainActor
   class Manager: ObservableObject {
       @Published var servicesList: [ServiceInfo] = []
       private var runtimes: [UUID: ServiceRuntime] = [:]

       func getRuntime(id: UUID) -> ServiceRuntime? {
           return runtimes[id]
       }
   }
   ```

3. **Subscribe to runtime changes to auto-refresh list**:
   ```swift
   private func subscribeToRuntime(_ runtime: ServiceRuntime) {
       runtime.objectWillChange.sink { [weak self] _ in
           self?.refreshServicesList()
       }
       .store(in: &cancellables)
   }

   func refreshServicesList() {
       servicesList = runtimes.values.map { runtime in
           ServiceInfo(/* map only lightweight properties */)
       }
   }
   ```

4. **Let @Published trigger updates automatically** - Never manually call `objectWillChange.send()` in CRUD methods

5. **Use on-demand fetching for heavy data**:
   ```swift
   // In detail view
   if let runtime = manager.getRuntime(id: serviceInfo.id) {
       runtime.start()
   }
   ```

**DO NOT:**

1. ❌ **NEVER observe objects with frequently updating @Published properties in list views**:
   ```swift
   // WRONG - logs update 10x/second, causes constant re-renders
   struct ServiceRow: View {
       @ObservedObject var service: ServiceRuntime
   }

   // CORRECT - lightweight, stable data
   struct ServiceRow: View {
       let serviceInfo: ServiceInfo
       let manager: ServiceManager
   }
   ```

2. ❌ **NEVER use manual refresh triggers**:
   ```swift
   // WRONG
   @Published var listRefreshTrigger = UUID()

   func addItem() {
       items.append(newItem)
       listRefreshTrigger = UUID()  // ❌ Never do this
       objectWillChange.send()      // ❌ Never do this
   }

   // CORRECT
   func addItem() {
       items.append(newItem)  // ✓ @Published triggers update
   }
   ```

3. ❌ **NEVER create computed properties that recreate publishers**:
   ```swift
   // WRONG - infinite loop!
   var servicesPublisher: AnyPublisher<Void, Never> {
       manager.objectWillChange.eraseToAnyPublisher()
   }

   // CORRECT - use @ObservedObject
   @ObservedObject var manager: ServiceManager
   ```

4. ❌ **NEVER pass full runtime objects to list item views**:
   ```swift
   // WRONG
   ForEach(manager.services) { service in  // ❌ Full runtime
       ServiceRow(service: service)
   }

   // CORRECT
   ForEach(manager.servicesList) { serviceInfo in  // ✓ Lightweight
       ServiceRow(serviceInfo: serviceInfo, manager: manager)
   }
   ```

5. ❌ **NEVER forget to store Combine subscriptions**:
   ```swift
   // WRONG - subscription will be deallocated
   manager.objectWillChange.sink { _ in
       self?.objectWillChange.send()
   }

   // CORRECT
   manager.objectWillChange.sink { _ in
       self?.objectWillChange.send()
   }
   .store(in: &cancellables)  // ✓ Must store
   ```

#### Example: ServiceManager Architecture

**ServiceInfo (Lightweight)**:
```swift
struct ServiceInfo: Identifiable, Equatable, Hashable {
    let id: UUID
    let name: String
    let isRunning: Bool
    let isExternallyManaged: Bool
    let hasPortConflict: Bool
    let processingAction: ServiceAction?
    let port: Int?
    let workingDirectory: String
    let command: String
}
```

**ServiceManager (Manager)**:
```swift
@MainActor
class ServiceManager: ObservableObject {
    @Published var servicesList: [ServiceInfo] = []  // Lightweight, public
    private var runtimes: [UUID: ServiceRuntime] = [:]  // Heavy, private
    private var cancellables = Set<AnyCancellable>()

    func getRuntime(id: UUID) -> ServiceRuntime?

    private func subscribeToRuntime(_ runtime: ServiceRuntime) {
        runtime.objectWillChange.sink { [weak self] _ in
            self?.refreshServicesList()
        }.store(in: &cancellables)
    }

    func refreshServicesList() {
        servicesList = runtimes.values.map { ServiceInfo(...) }
    }
}
```

**ServiceRuntime (Heavy Runtime)**:
```swift
@MainActor
class ServiceRuntime: ObservableObject {
    @Published var logs: String = ""  // Updates 10x/second
    @Published var isRunning: Bool = false
    // ... process, pipes, etc.
}
```

**ServiceManagerState (Module State)**:
```swift
@MainActor
class ServiceManagerState: ObservableObject {
    static let shared = ServiceManagerState()
    @Published var manager: ServiceManager
    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.manager = ServiceManager(...)

        // Forward manager changes to state
        manager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)
    }
}
```

**Views**:
```swift
// List view - observes lightweight state
struct ServiceListItem: View {
    let serviceInfo: ServiceInfo  // Lightweight
    let manager: ServiceManager

    var body: some View {
        HStack {
            Text(serviceInfo.name)
            if serviceInfo.isRunning {
                Circle().fill(.green)
            }
        }
        .onTapGesture {
            // Fetch heavy data on-demand
            manager.getRuntime(id: serviceInfo.id)?.start()
        }
    }
}

// Detail view - can observe heavy runtime
struct ServiceDetailView: View {
    @ObservedObject var service: ServiceRuntime  // OK here

    var body: some View {
        ScrollView {
            Text(service.logs)  // Frequent updates OK in detail view
        }
    }
}
```

#### Performance Testing

Before committing any state management changes:

1. **Check CPU usage** with Activity Monitor or `htop`
2. **Test import/CRUD operations** - UI must update immediately
3. **Test with running services** - CPU should remain low
4. **Profile memory** - No leaks after operations

### Core Infrastructure

**Shell commands** (all modules):
- Run via `Process` with `/bin/zsh -c` (or `-l -c`) on a background task, never on the main thread
- Environment comes from `ProcessEnvironment.shared.getEnvironment(...)`. Use `withAWSProfile:region:` for AWS calls.
- For new code, prefer `ShellCommand.run(tool, args, env:)` (`Core/Utilities/ShellCommand.swift`). It takes an argument array with no shell, so user input can't inject commands.

**Process Management** (ServiceRuntime):
- Services run as `/bin/zsh` processes
- Streams stdout/stderr via Pipe with live readability handler
- Ring buffer storage with fixed size and proactive trimming
- Pattern-based error/warning detection
- Automatic stack trace collection after errors
- Port conflict detection via `lsof`
- Process termination and restart capabilities

**Reusable UI Components** (`Core/Components/`):
- **VariantComponents**: Buttons with primary/danger/ghost variants
- **FormComponents**: Form fields, labels, text editors
- **ServiceOutputPanel**: Log viewer with search and error/warning tabs
- **LogView**: Virtualized log rendering with syntax highlighting
- **CopyableField**: One-click copy text fields
- **RelativeTimeText**: Auto-updating relative timestamps
- **ErrorWarningListView**: Shared error/warning list display
- **ModuleDetailHeader**: Standard header for module detail views
- **ModuleSidebarList**: Reusable sidebar list with toolbar
  - Pass `orderKey` to let the user drag rows into their own order (`Core/Utilities/SidebarOrder.swift`, UserDefaults `sidebarOrder.<key>`). Each order is read once and cached; it only changes on a drag. `orderGroup` sorts first (pinned services). Leave it off for nested lists (Docker). The module list uses key `modules`.
- **CommandOutputView / OutputSlideOver**: Show a command's output log (`CommandOutputViewModel`)
- **DashboardCard, StatCard**: Dashboard widget building blocks
- **AuthenticationGateView**: Biometric lock screen
- **PlainTextEditor**: NSTextView wrapper without smart quotes

**Utilities** (`Core/Utilities/`):
- **LogParser**: Real-time error/warning detection with pattern matching
  - Error patterns: "error", "fail", "exception", "panic", "traceback", etc.
  - Warning patterns: "warning", "deprecated", "caution", etc.
  - Automatic stack trace collection after errors
- **ProcessEnvironment**: Shell environment variable resolution
- **StorageManager**: UserDefaults persistence layer with Codable support
- **ImportExportManager**: JSON import/export with file panels (NSSavePanel/NSOpenPanel)
- **AlertQueue**: Sequential alert presentation to prevent overlapping dialogs
- **KeychainManager**: Secure storage wrapper for Apple Keychain Services API
  - Save/retrieve/delete operations
  - Support for String and Data types
  - Error handling with KeychainError enum
- **BiometricAuthManager**: LocalAuthentication integration
  - Touch ID/Face ID/Password authentication
  - Session-based authentication caching
  - Session invalidation on app background/terminate
- **AWSVaultServerManager**: Cached aws-vault credential sessions per profile
- **ToastQueue**: Sequential toast messages (one per module state, attached in `ContentView`)
- **BackupManager / FileEncryption**: Encrypted S3 backup and restore
- **SecretVault** (`Core/Utilities/SecretVault.swift`): every secret DevDash stores (via `KeychainManager`) is sealed with AES-GCM under a key derived from a Secure Enclave key with a user-presence rule. The start-up login's authenticated `LAContext` unlocks it once per session, so there are no Keychain prompts, even after rebuilds (nothing depends on the code signature). Files live in `~/Library/Application Support/DevDash/Vault` (owner-only). Values still only in the old Keychain (service `com.devdash.credentials`) are copied into the vault on first read; the Keychain copies are left in place. `BiometricAuthManager.invalidateSession()` locks the vault.
- **TerminalLauncher**: Opens commands (e.g. SSH) in a new iTerm2 tab, or a Terminal window when iTerm2 isn't installed

**Theme System** (`Core/Theme/AppTheme.swift`):
- Centralized typography (h1, h2, h3, body, caption)
- Color palette with gradient support
- Responsive accent color switching per module

**Performance Optimizations**:
- Debounced search (300ms delay)
- Lazy virtualized log rendering
- Ring buffer storage for logs (fixed size, automatic trimming)
- Async operations for shell commands and AWS CLI calls
- Proper resource cleanup (processes, tasks, observers)

## UI Design Checklist

Approved on the Repositories module (Dec 2026). Apply it to every screen. Shared pieces are in
`Core/Components` and `Modules/Repositories/Views/RepoBranchPanels.swift`.

**Layout**
- Page = short summary (title, chips under it, one grey line) on the left, action tiles on the right of the same row
  (`ViewThatFits`; tiles wrap with `FlowLayout`). Below it, a full-width list with roomy rows.
- Clicking a row opens details and actions in a right side panel (`SidePanel`, ~460 pt). Not inline, not a sheet.
- Panel content: chips, `ActionTiles`, `TaskStatusView`, then `InfoBox` blocks (label left, value right via `infoLine`).
  Panel buttons sit on the right.
- Secondary content is folded: `FoldBox` (box with a header row and count) or `FoldSection`. Show only what is needed.
- Tabs with counts in the label ("Changes (12)"). Tabs and search on one row.
- Long-running tasks show logs in the panel (`OutputLog`) and a clear result line.

**Forms**
- Sheets use `SheetForm`: fixed title bar with a subtitle, roomy body, fixed footer with buttons on the right,
  primary button `.borderedProminent` (red tint when destructive). Width 600 to 760.
- Required fields up top. Everything optional goes in a `FoldBox`, open only when it already has values.
- Text fields use `.textFieldStyle(.app)` or `InputField` (taller, bordered, accent while typing). Never `.roundedBorder`.
- Pickers: `label: { EmptyView() }`, `.labelsHidden().fixedSize()`, flush left. Checkboxes: `CheckBox` / `CheckRow`.
- "Add" buttons: a bordered button with a "+" label. Row remove: `RemoveRowButton` (grey trash, red on hover).
- Controls are `.extraLarge` app-wide.
- Any picker over a list that can grow (databases, profiles, credentials, instances, scripts, services) uses `SearchPicker` / `SearchPickerList` (Core/Components): search, group tabs with counts, keys. Plain `Picker` only for short fixed choices.
- Pages where the work area matters (DB Explorer) keep details in a side panel opened by a tile, not folded above the work area.
- Everything in forms and boxes is left-aligned. Never centred (InfoBox and CheckRow lead-align their content).
- Inline buttons inside list rows use `.controlSize(.regular)` so rows stay compact.
- Numbers like ports in `Text`: use `Text(verbatim:)` or `String(n)`. `Text("\(port)")` adds a thousands separator ("8,086").

**Buttons and labels**
- Prefer labelled buttons and tiles. Button text never truncates, never ends in "…".
- Icon-only buttons always get `.tip("Label")` (instant tooltip). `VariantButton(tooltip:)` does it already.
- Clickable things get `.pointerStyle(.link)`.
- Icons: no sparkles (that means AI). Use plain symbols (brush for tidy up, trash for delete).

**Search and keys**
- `SearchBox` (bigger, ⌘F hint, `shortcut: true` once per screen). Up/Down move, Return picks, Esc clears then closes.
- Lists get `.listKeys(move:enter:escape:space:)`. Cmd-1… switch tabs.
- Branch picking always uses `BranchSelector` / `BranchPickerList` (scope tabs with counts, search, newest first).

**Safety**
- Destructive actions confirm with `.confirmAlert(... word:)`: the action stays disabled until a word is typed.
- Nothing destructive on remotes. Network actions only on a button press.

**Colours**
- Chips and accents use soft (pastel) green, blue, orange, red, grey, white or black only. Never pink, purple or
  indigo, anywhere in the app. Keep colour sparing: neutral grey for plain facts (Script, Merge, Pinned).

**Spacing**
- Not cluttered: rows ≥ 30 pt, 14 pt padding inside boxes, 18 to 24 pt between sections. Don't leave large empty areas either.

## Development Commands

This is a standard Xcode project. No build scripts, tests, or linters are configured.

**Build & Run:**
Open `DevDash.xcodeproj` in Xcode and use Cmd+R to build and run.
Command line build: `xcodebuild -project DevDash.xcodeproj -scheme DevDash build`

**Platform:**
macOS only (uses AppKit for file panels)

**Requirements:**
- macOS 26.2+ (deployment target in the project)
- aws-vault installed and configured with profiles
- AWS CLI v2 installed
- Docker CLI + Colima (Docker Manager only)
- Full Disk Access (Storage Manager only, for a complete scan)

## Data Storage

**Services:**
- Persisted to `UserDefaults` with key "services" as JSON-encoded array of `ServiceConfig`
- Import/Export uses JSON format via `NSSavePanel`/`NSOpenPanel`

**EC2 Instance Groups:**
- Persisted to `UserDefaults` with key "instanceGroups" as JSON-encoded array of `InstanceGroup`

**Other UserDefaults keys** (all via `StorageManager.shared`, JSON-encoded arrays):
- "awsVaultProfiles", "containers", "backupConfig", "lastBackupStatus"
- Credentials metadata in UserDefaults. Passwords and secret fields in Keychain.
- Storage scan settings via `StorageScanSettingsManager`

## Key Behaviors

**Services:**
- Services can only run if ports are free (checked via `lsof`)
- Log parsing happens in real-time as output arrives
- Search in logs highlights matches with yellow background
- Auto-scroll disabled when searching logs
- Import replaces services with matching names, adds new ones

**EC2 Instances:**
- IP fetches run asynchronously (no UI blocking)
- Last known IP and fetch timestamp cached locally
- Manual fetch only (no auto-refresh)
- aws-vault prompts for credentials if session expired
