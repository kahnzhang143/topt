---
name: topt-config-check
description: Inspect JSON/XML or text configuration without changing secrets.
version: 1.0.0
---

# Check configuration
Ask which file and behavior matter; do not enumerate secrets or scan the whole machine.
Read through authorized tools. Never paste credentials into the reply or a model request.
Check syntax, required fields, precedence and clearly supported schema; distinguish unknown fields.
For XML, do not resolve external entities. Parsing is not proof of business correctness.
Preserve raw values, encoding and comments. Do not claim parse/serialize is lossless.
Present a small proposed diff first; edit only when the user requested it and permissions allow.
