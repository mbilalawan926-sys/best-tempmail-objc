# Changelog

## 1.0.0 (29 Dec 2026)

First release. Objective-C for Apple platforms, no dependencies. Blocking methods for tests and completion-handler methods for apps.

- Inboxes: create, read, delete (idempotent).
- Messages: list with every server-side filter, read, attachments, code and link extraction.
- Waits that look at mail already arrived first, honour the caller's full timeout, poll the listing when filtered, and pause on a short 429.
- Webhook signature verification with a replay window.
