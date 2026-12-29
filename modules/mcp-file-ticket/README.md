# mcp-file-ticket

One tool, `file_ticket`, with which an agent reports broken infrastructure: it writes a ticket into
`homelab.ticketsFolder`, or adds a note to the open ticket of the same title.

It is a tool rather than a file write so that opencode, which may not touch anything outside its session folder, can
report too. It is on in every project, and in opencode's managed settings so that a folder without project settings has
it as well. The tool's own description tells the agent when to use it.

```sh
python3 -m unittest discover modules/mcp-file-ticket
```
