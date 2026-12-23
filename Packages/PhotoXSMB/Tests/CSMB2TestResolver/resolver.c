// PhotoX's own (Apache-2.0), tests only.
//
// Linked into PhotoXSMB's test bundle, this getaddrinfo() is the one the
// bundle's code (libsmb2 included) calls. A few reserved names (.test, RFC
// 6761) resolve to fixed address lists, to try connecting to a name with
// several addresses; every other lookup goes to the system's getaddrinfo().
// freeaddrinfo() is replaced too: it frees the lists made here itself and
// passes the rest on.
//
// 127.0.0.2 never answers on macOS (only 127.0.0.1 is on lo0, so a connect
// there gets no reply and never leaves the machine); on Linux all of
// 127.0.0.0/8 is local. ::2 has no route here (a connect fails at once).
// Hints are ignored for these names: every entry is TCP.
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>

#include "CSMB2TestResolver.h"

typedef int (*resolve_fn)(const char *, const char *, const struct addrinfo *, struct addrinfo **);
typedef void (*free_fn)(struct addrinfo *);

struct test_address {
        const char *address;
        int port;       /* 0: the port asked for */
};

struct test_name {
        const char *name;
        struct test_address entries[2];
};

static const struct test_name names[] = {
        /* Nobody answers at the first; the test server is at the second. */
        { "photox-first-address-never-answers.test", { { "127.0.0.2", 0 }, { "127.0.0.1", 0 } } },
        /* The second refuses at once (port 1) while the first is pending. */
        { "photox-silent-then-refused.test", { { "127.0.0.2", 0 }, { "127.0.0.1", 1 } } },
        /* The second can't even be started (no route) while the first is
         * pending. */
        { "photox-silent-then-unroutable.test", { { "127.0.0.2", 0 }, { "::2", 0 } } },
};

/* Marks the entries made here (ai_canonname is otherwise unused by them). */
static char made_here[] = "photox-test-resolver";

void freeaddrinfo(struct addrinfo *list)
{
        if (list == NULL) {
                return;
        }
        if (list->ai_canonname == made_here) {
                while (list != NULL) {
                        struct addrinfo *next = list->ai_next;
                        free(list);
                        list = next;
                }
                return;
        }
        free_fn real = (free_fn)dlsym(RTLD_NEXT, "freeaddrinfo");
        if (real != NULL) {
                real(list);
        }
}

static struct addrinfo *make_entry(const struct test_address *entry, int asked)
{
        uint16_t port = htons((uint16_t)(entry->port != 0 ? entry->port : asked));
        /* One block per entry, freed by freeaddrinfo() above. */
        struct addrinfo *ai = calloc(1, sizeof(struct addrinfo) + sizeof(struct sockaddr_in6));

        if (ai == NULL) {
                return NULL;
        }
        if (strchr(entry->address, ':') != NULL) {
                struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)(ai + 1);

                sin6->sin6_len = sizeof(struct sockaddr_in6);
                sin6->sin6_family = AF_INET6;
                sin6->sin6_port = port;
                inet_pton(AF_INET6, entry->address, &sin6->sin6_addr);
                ai->ai_family = AF_INET6;
                ai->ai_addrlen = sizeof(struct sockaddr_in6);
                ai->ai_addr = (struct sockaddr *)sin6;
        } else {
                struct sockaddr_in *sin = (struct sockaddr_in *)(ai + 1);

                sin->sin_len = sizeof(struct sockaddr_in);
                sin->sin_family = AF_INET;
                sin->sin_port = port;
                inet_pton(AF_INET, entry->address, &sin->sin_addr);
                ai->ai_family = AF_INET;
                ai->ai_addrlen = sizeof(struct sockaddr_in);
                ai->ai_addr = (struct sockaddr *)sin;
        }
        ai->ai_socktype = SOCK_STREAM;
        ai->ai_protocol = IPPROTO_TCP;
        ai->ai_canonname = made_here;
        return ai;
}

int getaddrinfo(const char *host, const char *service, const struct addrinfo *hints, struct addrinfo **res)
{
        const struct test_name *found = NULL;
        struct addrinfo *head = NULL, **tail = &head;
        size_t i;

        for (i = 0; host != NULL && i < sizeof names / sizeof names[0]; i++) {
                if (strcmp(host, names[i].name) == 0) {
                        found = &names[i];
                }
        }
        if (found == NULL) {
                resolve_fn real = (resolve_fn)dlsym(RTLD_NEXT, "getaddrinfo");
                return real == NULL ? EAI_FAIL : real(host, service, hints, res);
        }
        for (i = 0; i < sizeof found->entries / sizeof found->entries[0]; i++) {
                struct addrinfo *ai = make_entry(&found->entries[i], service != NULL ? atoi(service) : 0);

                if (ai == NULL) {
                        freeaddrinfo(head);
                        return EAI_MEMORY;
                }
                *tail = ai;
                tail = &ai->ai_next;
        }
        *res = head;
        return 0;
}
