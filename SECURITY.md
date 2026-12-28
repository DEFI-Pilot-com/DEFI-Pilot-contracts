# Security Policy

## Reporting a vulnerability

Please do not report security vulnerabilities through public GitHub issues, pull requests, or discussions.

Report them privately through one of these channels:

- GitHub: the [Report a vulnerability](https://github.com/DEFI-Pilot-com/DeFi-Pilot-contracts/security/advisories/new) form on the Security tab of this repository.
- Email: security@defi-pilot.com.

Please include:

- a description of the issue and its impact;
- the affected contract and function, and the commit or deployed address;
- the steps to reproduce it, preferably a Foundry test or another proof of concept;
- the network and block number, if the issue depends on on-chain state.

## What to expect

We will acknowledge your report within 24 hours. We will keep you informed while we assess and fix the issue, and we will agree with you on the timing of any public disclosure.

Please give us reasonable time to fix the issue before you disclose it. Do not exploit the issue beyond what is necessary to demonstrate it, and do not test against deployed contracts that hold user funds. Use a local fork instead.

We will not take legal action against researchers who act in good faith under this policy.

## Scope

In scope:

- the contracts in [`src/`](src/) at the latest commit of the default branch;
- deployed contracts whose verified source code matches this repository.

Out of scope:

- issues already described in [accepted-findings.md](accepted-findings.md);
- the test suite and the network presets in [`test/`](test/);
- vulnerabilities in third-party protocols and dependencies, unless the code in this repository makes them exploitable;
- websites, applications, and off-chain services.