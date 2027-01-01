# saltbox-actions: agent instructions

[README.md](README.md) says what the gem does, and [CHANGELOG.md](CHANGELOG.md) what changed in each version.

- **Keep it DRY (Don't Repeat Yourself).** The gem exists so an app writes each action once. Hold its own code to that too. Typed copies drift apart without breaking anything, so nobody notices until someone is misled.
- **Follow how it's already done here,** and remove what your change replaces.
- **Try the change in an app that uses the gem.** Say what you didn't check.
- **Ask first where a mistake is hard to undo:** public class names, method names and settings, because apps depend on them.

Add a line below when something about this repo catches you out, so the next agent knows.

## This repo

- The core needs only Rails and `json_schemer`. Anything else is an optional adapter in `lib/saltbox/actions/adapters/`.
- A change an app would notice gets a line in the changelog.
- No check runs on a pull request by itself, so run the tests before you open one.
