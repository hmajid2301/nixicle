---
name: ste
description: Use when the user asks for Simplified Technical English, ASD-STE100, or an STE review of technical text.
---

# Simplified Technical English

Use [ASD-STE100 Issue 9](https://www.asd-ste100.org/assets/files/ASD-STE100_ISSUE9.pdf) for the requested text. Part 1 gives the writing rules. Part 2 gives the dictionary.

- Use dictionary words with their approved meaning and part of speech. Use technical nouns and verbs as permitted by the standard. Use the same term each time for the same thing.
- Use active voice and simple verb forms. Write without contractions. Replace a semicolon with a full stop where it separates two statements.
- In procedures, use the imperative and a maximum of 20 words in each sentence. Give one instruction in each sentence unless the actions occur at the same time. If an action has a condition, put the condition before the command and separate them with a comma.
- In descriptions, use a maximum of 25 words in each sentence. Give one topic in each paragraph. Use a maximum of six sentences in each paragraph.
- Keep commands, code, identifiers, and quotations unchanged. Keep all conditions, warnings, and technical facts from the source.

For a rewrite, return the revised text. For a review, cite the affected text, the applicable rule or dictionary entry, and a correction. Identify words or meanings that you could not verify. Do not claim full compliance unless you checked the applicable rules and dictionary entries.

## Example

Before: “To facilitate a seamless restart, verify that no process is using `app.sock` before removing it and executing `systemctl --user restart app.service`.”

After:

1. Make sure that no process uses `app.sock`.
2. Remove `app.sock`.
3. Run `systemctl --user restart app.service`.
