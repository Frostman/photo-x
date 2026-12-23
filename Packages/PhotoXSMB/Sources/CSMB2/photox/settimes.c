// PhotoX's own (Apache-2.0): sets an open file's modification time, which
// libsmb2's synchronous API has no call for. Only libsmb2's public API: a
// SET_INFO request (FileBasicInformation) queued on the context, then the
// context serviced until its reply, the way libsmb2.h describes driving
// async calls.
#ifdef HAVE_CONFIG_H
#include "config.h"
#endif
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "../include/shim.h"
#include "smb2/libsmb2-raw.h"

/// Shared by the caller and the request's callback, on the heap: libsmb2
/// calls every queued request's callback at some point (its reply, a
/// timeout, the connection's end), possibly after the caller has given up
/// waiting. Whoever is last frees it.
struct photox_set_info_wait {
    int done;
    int status;
    /// The caller stopped waiting: the callback frees this when it comes.
    int abandoned;
};

static void photox_set_info_done(struct smb2_context *smb2, int status, void *command_data, void *private_data) {
    (void)smb2;
    (void)command_data;
    struct photox_set_info_wait *wait = private_data;
    if (wait->abandoned) {
        free(wait);
        return;
    }
    wait->status = status;
    wait->done = 1;
}

/// Gives up on a request still queued: its callback frees `wait` later.
static int photox_give_up(struct photox_set_info_wait *wait, int result) {
    wait->abandoned = 1;
    return result;
}

int photox_smb2_set_modified(struct smb2_context *smb2, struct smb2fh *fh, int64_t seconds, int32_t microseconds) {
    struct smb2_file_basic_info info;
    memset(&info, 0, sizeof(info));
    // Zero leaves a time as it is. The change time gets the same value:
    // servers that keep it (Windows) show it, and some (impacket) apply
    // the times only with both set.
    info.last_write_time.tv_sec = (time_t)seconds;
    info.last_write_time.tv_usec = microseconds;
    info.change_time = info.last_write_time;

    struct smb2_set_info_request request;
    memset(&request, 0, sizeof(request));
    request.info_type = SMB2_0_INFO_FILE;
    request.file_info_class = SMB2_FILE_BASIC_INFORMATION;
    request.input_data = &info;
    smb2_file_id *id = smb2_get_file_id(fh);
    if (id == NULL) return -EINVAL;
    memcpy(request.file_id, *id, SMB2_FD_SIZE);

    struct photox_set_info_wait *wait = calloc(1, sizeof(*wait));
    if (wait == NULL) return -ENOMEM;
    struct smb2_pdu *pdu = smb2_cmd_set_info_async(smb2, &request, photox_set_info_done, wait);
    if (pdu == NULL) {
        free(wait);
        return -ENOMEM;
    }
    smb2_queue_pdu(smb2, pdu);
    while (!wait->done) {
        struct pollfd pfd = { .fd = smb2_get_fd(smb2), .events = (short)smb2_which_events(smb2) };
        if (pfd.fd < 0) return photox_give_up(wait, -ENOTCONN);
        int ready = poll(&pfd, 1, 1000);
        if (ready < 0) {
            if (errno == EINTR) continue;
            return photox_give_up(wait, -errno);
        }
        // Serviced on a quiet second too, so libsmb2 can time the request out.
        if (smb2_service(smb2, ready == 0 ? 0 : pfd.revents) < 0) {
            // The callback may have run while servicing (with an error).
            if (wait->done) break;
            return photox_give_up(wait, -ENOTCONN);
        }
    }
    int status = wait->status;
    free(wait);
    return status;
}
