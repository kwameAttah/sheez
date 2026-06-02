# Foodbase Mobile

The **tenant** Foodbase app, built with **Flutter** for **mobile, tablet and
desktop** (Android, iOS, web, Windows, macOS, Linux).

This is a **client rewrite** of the React tenant web app (`../client`). It talks
to the **same backend** (`../server`, the Express REST API at `/api/*`) and the
**same Firebase project** (`gofoodbase`) for Auth, Firestore and Storage. No
backend changes are required. Super-admin is intentionally **not** part of this
app.

## Architecture

```
lib/
  main.dart                  # bootstrap: Firebase.initializeApp + ProviderScope
  firebase_options.dart      # gofoodbase config (web filled in; run flutterfire for native)
  src/
    app.dart                 # MaterialApp.router + theme
    core/
      config/                # AppConfig (API base url via --dart-define)
      network/               # ApiClient (Dio + Firebase ID-token interceptor), envelopes
      theme/                 # warm-artisan palette, typography, shadows -> ThemeData
      widgets/               # AppButton, AppCard, AppTextField, StatusChip, MoneyText, states
      utils/                 # money/date formatting
    routing/app_router.dart  # go_router + auth redirect guard
    models/                  # Dart port of client/src/types
    features/<feature>/
      data/                  # <X>Repository (Dio calls; mirrors client/src/api/<x>.ts)
      application/           # Riverpod controllers/providers (mirrors Zustand stores)
      presentation/          # pages + widgets
```

- **State:** `flutter_riverpod` — analogue of the web app's Zustand stores +
  TanStack Query server cache.
- **Routing:** `go_router` with an auth-aware redirect (replaces `ProtectedRoute`).
- **Theme:** the web "warm artisan" palette (terracotta / sage / cream /
  charcoal) and DM Serif Display / DM Sans / JetBrains Mono fonts, ported to a
  single `ThemeData` so the look matches the web app.

## First-time setup

The Flutter SDK generates the native runner folders; this repo only owns `lib/`
and the project meta files. From this directory:

```sh
# 1. Generate platform runners (keeps the existing lib/).
flutter create . \
  --platforms=android,ios,web,windows,macos,linux \
  --org com.gofoodbase --project-name foodbase_mobile

# 2. Wire native Firebase apps to the gofoodbase project.
#    (regenerates firebase_options.dart with native app IDs)
dart pub global activate flutterfire_cli
flutterfire configure --project=gofoodbase

# 3. Install dependencies.
flutter pub get
```

## Running

The native app needs an **absolute** API origin (the web app used a relative
`/api`). Pass it at build/run time:

```sh
flutter run -d <device> \
  --dart-define=API_BASE_URL=https://<your-hosting-domain>/api
```

`API_BASE_URL` defaults to the production hosting origin (see
`lib/src/core/config/app_config.dart`).

## Quality gate

```sh
flutter analyze     # must be clean
flutter test        # model JSON round-trips + cart math
```

## Delivery roadmap

Built in phases, each a self-contained commit:

1. ✅ **Foundation + core** — auth, dashboard, POS (session/cart/checkout/
   receipt), products, sales.
2. ✅ **Inventory & catalog** — categories (CRUD), inventory (stock levels +
   adjustments), store/POS settings. _(modifiers, media, tax screens to follow)_
3. ✅ **Kitchen & KDS** — kitchen (ingredients/recipes/preparations/waste tabs),
   Kitchen Display board, tables.
4. ✅ **Delivery** — customers (CRUD + tiers), delivery orders (status flow +
   driver assign), zones (CRUD), drivers. _(gift orders to follow)_
5. ✅ **Finance** — transactions (+summary, record), daily cash (reconcile),
   budgets (vs-actual), vendors (CRUD), vendor invoices.
6. ✅ **Growth & ops** — users (CRUD + reset password), reports hub, coupons,
   credits, **SMS** (dashboard/campaigns/templates/wallet), **roles &
   permissions** editor, **feedback** (forms + responses), **online-store**
   (public-link analytics), **gift packages**.

All six phases are in. The web feedback *form builder* (question/option editing)
and SMS *segment builder* remain web-only authoring tools; the mobile app
manages/lists/sends against what they produce.

7. ✅ **Offline POS** — the register keeps selling with no internet and syncs on
   reconnect. A Hive **cache + outbox** (`lib/src/features/offline/`) backs it:
   catalog/session/settings read from the local cache when offline; checkout
   queues a `CREATE_SALE` mutation with a client UUID idempotency key and an
   `OFF-YYYYMMDD-NNNN` receipt, optimistically decrementing cached stock. A
   `SyncController` flushes the outbox FIFO (with retry/backoff) the moment
   connectivity returns, replaying to `POST /sync/push` — the same idempotent
   endpoint the web client uses, so the server dedups replays and reassigns the
   canonical `RCP-…` receipt. A status chip in the app chrome shows Online /
   Offline / Syncing / *N pending*. Sessions still require connectivity to
   open/close. _Note: offline manual stock-adjustment sync is not included — the
   backend `/sync/push` has no `UPDATE_STOCK` handler (would need a small server
   change)._
