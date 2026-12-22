import CSMB2

/// libsmb2 as built into this framework.
public enum SMBLibrary {
    /// The libsmb2 commit this build uses (scripts/fetch-libsmb2.sh).
    public static let commit = "e6b47fe4bea553aa4297810f67989d9158555b88"

    /// Whether the library can make (and free) a client context: the
    /// smallest check that it's linked and works.
    public static func canMakeContext() -> Bool {
        guard let context = smb2_init_context() else { return false }
        smb2_destroy_context(context)
        return true
    }
}
