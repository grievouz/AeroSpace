import AppKit
import Common

struct WorkspaceBackAndForthCommand: Command {
    let args: WorkspaceBackAndForthCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        // Unpinned-workspaces fork: back-and-forth follows the same rule as `workspace X` -
        // an invisible prev workspace is summoned to the focused monitor
        return .from(bool: prevFocusedWorkspace?.summonOrFocus(on: globalFocus.workspace.workspaceMonitorInfo) == true)
    }
}
