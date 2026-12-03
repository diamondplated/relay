# Third-party software

Relay is licensed under the GNU AGPL v3 (see `LICENSE`). The helper, `relay-core`,
includes these Go modules, each under its own licence:

| Module | Licence |
|---|---|
| go.mau.fi/mautrix-gmessages (libgm) | GNU AGPL v3 |
| go.mau.fi/util | Mozilla Public License 2.0 |
| github.com/rs/zerolog | MIT |
| github.com/mattn/go-colorable | MIT |
| github.com/mattn/go-isatty | MIT |
| github.com/google/uuid | BSD 3-Clause |
| google.golang.org/protobuf | BSD 3-Clause |
| golang.org/x/crypto, net, sys, text, exp | BSD 3-Clause |

The exact versions are pinned in `helper/go.mod` and `helper/go.sum`. The app itself uses
only Apple's system frameworks.

Google and Google Messages are trademarks of Google LLC. Relay is not affiliated with
or endorsed by Google.
