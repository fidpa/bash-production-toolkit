# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in Bash Production Toolkit, please report it responsibly:

1. **Do NOT** open a public issue
2. **Use GitHub Security Advisories**: Navigate to the [Security tab](https://github.com/fidpa/bash-production-toolkit/security/advisories) and click "Report a vulnerability"
3. **Provide details**:
   - Description of the vulnerability
   - Steps to reproduce
   - Potential impact
   - Suggested fix (if available)

## Response Timeline

- **Initial Response**: Within 72 hours
- **Status Update**: Within 7 days
- **Fix Timeline**: Depends on severity (critical issues prioritized)

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 4.x.x   | :white_check_mark: |
| 3.x.x   | :x:                |
| 2.x.x   | :x:                |
| 1.x.x   | :x:                |

The 3.x line ended with v4.0.0; there are no backports to it. On 3.x and older,
`secure-file-utils.sh` uses a temp directory with a predictable name in `/tmp`
without checking who owns it, so another local user can replace the content of the
files it writes (CWE-379), `on_device` and `not_on_device` in
`device-detection.sh` pass their arguments to `eval` (CWE-95), and `alerts.sh`
shows the webhook URL with its token in the process list (CWE-214).

The 2.x line ended with v3.0.0, which reworked the output channels of
`logging.sh`; there are no backports to it. That includes the fix in
`error-handling.sh` v1.1.0, which stopped evaluating caller-supplied command
strings (CWE-95): on 2.x, `handle_error` and `safe_execute` still pass their
strings to `eval`. The 1.x line ended with v2.0.0, which removed the Telegram
delivery path of `alerts.sh`.

## Security Best Practices

When using Bash Production Toolkit in production:

- **Always source libraries**: Never execute them directly
- **Validate inputs**: Check all user-provided data
- **Use secure permissions**: `chmod 644` for libraries, `600` for sensitive configs
- **Review logs**: Monitor for unexpected behavior
- **Keep updated**: Use the latest stable version

## Disclosure Policy

We follow responsible disclosure:
- Security issues are fixed before public disclosure
- Credit is given to reporters (unless they prefer anonymity)
- CVE IDs are assigned for critical vulnerabilities
