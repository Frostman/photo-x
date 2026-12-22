// PhotoX's own (Apache-2.0): reads what a connected libsmb2 context agreed
// to. libsmb2's public API has no getter for these, so this one file reads
// its private context, compiled against the same pinned sources.
#ifdef HAVE_CONFIG_H
#include "config.h"
#endif
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include <errno.h>
#include "compat.h"
#include "smb2.h"
#include "libsmb2.h"
#include "libsmb2-private.h"
#include "../include/shim.h"

void photox_smb2_get_security(struct smb2_context *smb2, struct photox_smb2_security *out) {
    out->encrypted = smb2->seal ? 1 : 0;
    out->signing = smb2->sign ? 1 : 0;
    out->cipher = smb2->cypher;
    out->auth = (int)smb2->sec;
}
