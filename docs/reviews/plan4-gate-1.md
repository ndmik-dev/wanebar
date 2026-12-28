# Plan 4, gate 1 (Codex, 2026-12-28)

1. Disconnect reported success when the Keychain refused both the delete and the read. Fixed: only "deleted" or "not found" counts.
2. Cancel after the code exchange did not stop the wait for the lock or the save. Fixed; a cancelled wait for any provider lock now ends at once.
3. A failed save of a renewed Krea login was ignored, and saving could pass the 25 s limit. Fixed: saved with a second try; the extra 6 s are in SPEC §3.8. If both tries fail the owner has to connect again.
4. Changing the credit during a check kept the answer for the old one until the next check. Fixed: that answer is dropped and the source is asked again.
5. A connected workspace that hides its balance showed Connect instead of Disconnect. Fixed; the button has no test.
6. An event stream left open after the reply ran into the timeout. Fixed: reading stops at the reply.
7. VoiceOver said "no limits known yet" for Krea units without a monthly amount. Fixed.
