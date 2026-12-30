# Alerts

Every host that imports this module shares one dedicated, non-admin Matrix bot for alert posts. Its credential is the bare
access token in the fleet's shared `alert-bot` agenix secret; other Matrix bots use separate accounts and tokens. The module
reads the homeserver and alerts room from the fleet's alert settings.

## Test delivery

On each alerting host, run:

```sh
sudo post-alert test
```

A successful command posts `<host>: test alert` in the configured alerts room. If delivery fails, it retries for about 90
seconds, then exits nonzero and prints the alert and the last homeserver reply. Run the test on every alerting host after
changing their shared token.

## The bot and its token

Create the bot and issue its token with the chat server's [bot procedure](../matrix-synapse/README.md#create-a-bot-and-issue-its-token).
Choose an unused name, and invite the bot to the configured alerts room from an account allowed to do so: it joins when it
first posts, but cannot invite itself.

From the fleet repository root on an admin's workstation, edit the shared secret:

```sh
cd secrets
agenix -e shared/alert-bot.age
```

Enter only the token's value: no JSON, field name, `TOKEN=` prefix or other text. Deploy the changed secret to every
alerting host, then test each one.

To rotate the token, issue another one for the same bot, deploy it and test every host. Only then revoke the old one, as the
chat server's [revocation procedure](../matrix-synapse/README.md#revoke-one-credential-or-the-whole-bot) describes. After a
compromise, deactivate the bot there and start again with a new one. Until that is complete, undelivered alerts remain
available in the hosts' journals.

## State, backup and Matrix outages

The alert module has no state to back up or restore. `/var/lib/alerts` contains only alerts not yet delivered, delivery
transaction IDs, duplicate suppression and previous hardware observations. It is recreated automatically and starts
empty after a reinstall; losing it may repeat a currently detected alert, but loses no service data.

Each delivery retry uses the same Matrix transaction ID, so a lost response does not produce a second post. After the
retry window, a service-driven post writes the alert and the homeserver's last reply to the posting unit's journal.
There is no second notification channel, and nothing sends old alerts by itself when the homeserver returns: an unsent
one is posted when the same alert is raised again.