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

/// Clears the context's last error and NTSTATUS (libsmb2 keeps them until
/// the next error), so a failure is never read with an older call's status.
/// smb2_set_error is variadic, which Swift can't call.
static inline void photox_smb2_clear_error(struct smb2_context *smb2) {
    smb2_set_error(smb2, "");
}

#endif
