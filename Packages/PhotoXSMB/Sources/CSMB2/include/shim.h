// libsmb2's public API for Swift. The headers themselves are fetched with
// the library (scripts/fetch-libsmb2.sh) into include/smb2.
#ifndef CSMB2_H
#define CSMB2_H

#include <stdint.h>
#include <time.h>
#include <sys/types.h>
#include "smb2/smb2.h"
#include "smb2/smb2-errors.h"
#include "smb2/libsmb2.h"
#include "smb2/libsmb2-share-enum.h"

/// Frees a reply libsmb2 allocated (the share list). Declared in
/// libsmb2-raw.h, whose raw PDU calls PhotoX doesn't use.
void smb2_free_data(struct smb2_context *smb2, void *ptr);

/// Clears the context's last error and NTSTATUS (libsmb2 keeps them until
/// the next error), so a failure is never read with an older call's status.
/// smb2_set_error is variadic, which Swift can't call.
static inline void photox_smb2_clear_error(struct smb2_context *smb2) {
    smb2_set_error(smb2, "");
}

/// What a connected context agreed to (photox/security.c: libsmb2 has no
/// public getter for these).
struct photox_smb2_security {
    /// SMB3 encryption is on for this session (libsmb2 turns it on when the
    /// server or share requires it).
    int encrypted;
    /// Messages are signed. libsmb2 stops signing when the session is
    /// encrypted, but keeps it (under the encryption) when only the share
    /// requires encryption.
    int signing;
    /// The negotiated SMB2_ENCRYPTION_* cipher (SMB 3.1.1), or 0. Without
    /// OpenSSL, libsmb2 offers only AES-128-CCM.
    uint16_t cipher;
    /// enum smb2_sec: how the session authenticated.
    int auth;
};
void photox_smb2_get_security(struct smb2_context *smb2, struct photox_smb2_security *out);

/// Sets an open file's last write time (photox/settimes.c: libsmb2's sync
/// API has none). 0 on success, else a negative errno or the request's
/// failed status.
int photox_smb2_set_modified(struct smb2_context *smb2, struct smb2fh *fh, int64_t seconds, int32_t microseconds);

#endif
