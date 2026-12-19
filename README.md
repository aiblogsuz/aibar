# aibar by aiblogs

aibar is a macOS menu bar app for checking AI subscription limits, credits and API balances. It builds on [CodexBar](https://github.com/steipete/CodexBar) and keeps the CodexBar bundle identifier and executable for compatibility.

## Build and launch

Use macOS 14 or later, Python 3 and a Swift 6.2 or newer toolchain. From the repository root, build the app and run the focused tests.

```sh
./Scripts/build-minibar.sh --test
```

Quit any other copy of CodexBar, then run `open ./CodexBar.app`. This local build is ad hoc signed. It uses the preferences domain `local.minibar.CodexBar` and shares provider configuration with the CodexBar CLI. It has no automatic updater or widget.

## Read the menu bar

Click the icon and choose a provider from the top row. Open **… → Account settings** to configure it. Expand a reading to see details and reset times.

- **5h** shows the five-hour quota in blue. **Week** shows the weekly quota in green. The colored portion and percentage show what remains. A dash means a reading is unavailable.
- **ChatGPT** shows the selected percentage while both limits have room. If either limit runs out or is missing, available Codex credits appear as a whole number without a ring. The dropdown shows credits alongside both limits. These readings indicate available capacity. They cannot confirm how a particular request was billed.
- **Claude** shows weekly capacity when the account has no five-hour window. Fable appears only in the dropdown. Use **… → Add Claude account** for a separate Claude Code sign-in or **… → Show all Claude accounts** to inspect exhausted accounts.
- **Gemini** uses Gemini quota from Antigravity when enabled. Otherwise it uses the Gemini provider.
- **Claude Platform** appears under Claude. Open **… → Claude API settings** to connect the Console session. The balance comes from Console billing. The API key link shows only a saved suffix.
- **OpenRouter** and **DeepSeek** show wallet balances. OpenRouter’s **Key** amount is a separate spending cap.

Use the chart button to view **Monthly spend**. The graph uses available daily records. Local cost estimates can differ from billed charges.

## Switch without opening the dropdown

Swipe up or down with two fingers anywhere on the visible macOS menu bar. Horizontal swipes work too. Keep the pointer on the bar to hold the selection. Over the icon itself, you can also press **A** or use the mouse wheel.

Automatic rotation checks eligible subscriptions every seven seconds. Activity and remaining capacity influence the order, so a provider can appear on consecutive turns. Hovering over the icon or opening the dropdown pauses rotation. After a swipe, leaving the bar starts a fresh countdown. Manual cycling includes API balances and exhausted Claude accounts. Switching only changes the display.

## Refresh and reconnect

With the five-minute refresh setting, aibar can check the visible, usable subscription every five seconds. Other accounts refresh less frequently. API balances and billing dates follow separate schedules. Manual mode and low-power mode disable fast checks. Use the refresh arrow to update all accounts.

With automatic browser access, aibar first checks Claude Platform through its separately signed CLI. This lets the helper reuse its existing browser permission across restarts and menu-only updates. If the check fails, aibar tries the normal provider connection. Signing out, revoking access or replacing the helper can require a new sign-in or Keychain approval.

## Billing dates

The calendar beside an account shows the day of the month and the days left. Hover for the full date. Click the calendar or **+** to enter a date or choose **Connect billing** when available. Follow the sign-in for that account and use **Reload billing** if redirected.

Connected billing windows use separate persistent WebKit storage. Claude can also use a matching web session. ChatGPT requires OpenAI web access. Gemini looks for an explicit Google AI subscription date in Google Play. If the billing channel or sign-in is unsupported, use a manual date.

Provider dates take priority. A **~** marks a projected monthly or annual date. Quota resets do not set payment dates. aibar needs no Gmail access.

## Credits

Based on [CodexBar 0.87.0](https://github.com/steipete/CodexBar/tree/edd7b8be10ddb4deb3138c8dd4c443d1b0d88626) by Peter Steinberger and contributors. See [LICENSE](LICENSE) for the MIT license. The [DeepSeek artwork](https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/deepseek.svg) comes from homarr-labs/dashboard-icons.

<details>
<summary>Upstream CodexBar documentation</summary>

The [provider reference](docs/providers.md) describes the underlying CodexBar integrations. The upstream workflows in `Scripts/Fixtures/Upstream` are test fixtures. Build aibar using the command at the top of this page.

<a href="https://codexbar.app"><img src="docs/social.png?v=c748ba0754e2b1f9" alt="CodexBar — every AI coding limit in your menu bar. 116 providers." width="100%" /></a>

</details>
