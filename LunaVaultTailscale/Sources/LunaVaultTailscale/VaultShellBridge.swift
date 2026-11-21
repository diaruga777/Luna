#if os(iOS)
import Darwin
import Foundation
import LibTailscale
import LunaVaultBEP
import LunaVaultUI

public enum VaultShellBridge {
    public static let shell = VaultLocalShell(run: { root, request in
        let encoded = try JSONEncoder().encode(request)
        let script = String(decoding: encoded, as: UTF8.self)
        var descriptors = [Int32](repeating: -1, count: 2)
        guard pipe(&descriptors) == 0 else { throw VaultMacCommand.Failure("Couldn’t run the command.") }
        let readEnd = descriptors[0]
        let cancellation = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        let execution = Task.detached(priority: .userInitiated) {
            guard let reply = root.path.withCString({ path in
                script.withCString { lunashell_run(UnsafeMutablePointer(mutating: path), UnsafeMutablePointer(mutating: $0), readEnd) }
            }) else { throw VaultMacCommand.Failure("Couldn’t run the command.") }
            defer { free(reply) }
            return try JSONDecoder().decode(VaultLocalShell.Output.self, from: Data(bytes: reply, count: strlen(reply)))
        }
        return try await withTaskCancellationHandler {
            try await execution.value
        } onCancel: {
            try? cancellation.close()
        }
    }, openTerminal: { root in
        let descriptor = root.path.withCString { lunashell_open(UnsafeMutablePointer(mutating: $0)) }
        guard descriptor >= 0 else { throw VaultMacCommand.Failure("Couldn’t open the terminal.") }
        return descriptor
    })
}
#endif
