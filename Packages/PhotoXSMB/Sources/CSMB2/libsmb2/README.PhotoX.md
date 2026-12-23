# libsmb2, as built into PhotoX

This folder is libsmb2 (https://github.com/sahlberg/libsmb2), the SMB client
library inside the PhotoX mobile app. It's licensed under the GNU Lesser
General Public License 2.1 or later (COPYING, LICENCE-LGPL-2.1.txt), not
under PhotoX's Apache-2.0 licence.

It holds upstream commit e6b47fe4bea553aa4297810f67989d9158555b88's
client library (lib/ and the headers it needs, in upstream's layout) with
PhotoX's changes applied, from Packages/PhotoXSMB/patches:

- 0001-rename-that-replaces.patch
- 0002-set-an-open-files-times.patch
- 0003-read-what-a-connection-negotiated.patch
- 0004-sync-connect-tries-every-address.patch

Each changed file says so at its top. The changes are under the same licence
as the library. Upstream's build files, other platforms' folders, examples,
utilities and tests aren't here; Packages/PhotoXSMB/Package.swift is how this
folder is built.

scripts/fetch-libsmb2.sh makes this folder: change a patch (or the pinned
commit), run the script and commit the result. `scripts/fetch-libsmb2.sh
--check` confirms the folder is exactly upstream plus the patches.

Build: e6b47fe4bea553aa4297810f67989d9158555b88+fc3bbeb9d0aa0f8a
