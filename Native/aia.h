// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
/* Squirtle Dashboard LAN-only replacement for upstream lib/src/aia.h.
 * Upstream aia.h/aia.c/aia_openssl.c implement curl-based AIA certificate
 * chain recovery for the internet (holepunch/PSN) path and hard-depend on
 * libcurl. We never use that path (holepunch_session is always NULL), so
 * those files are not vendored. The only symbol the kept sources reference
 * is chiaki_aia_init() from common.c's chiaki_lib_init(); it is stubbed in
 * native/chiaki/remote_stubs.c. See native/chiaki/PATCHES.md. */
#ifndef CHIAKI_AIA_H
#define CHIAKI_AIA_H

#include <chiaki/common.h>

#ifdef __cplusplus
extern "C" {
#endif

ChiakiErrorCode chiaki_aia_init(void);

#ifdef __cplusplus
}
#endif

#endif
