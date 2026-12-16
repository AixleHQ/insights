<!DOCTYPE html>
<html lang="en" class="dark">
<head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="robots" content="noindex, nofollow">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Aixle Insights</title>
    <style>
        :root {
            --background: oklch(0.12 0.01 260);
            --foreground: oklch(0.95 0 0);
            --card: oklch(0.16 0.015 260);
            --card-foreground: oklch(0.95 0 0);
            --primary: oklch(0.65 0.25 260);
            --primary-foreground: oklch(0.12 0 0);
            --muted-foreground: oklch(0.65 0 0);
            --border: oklch(1 0 0 / 12%);
            --warning: oklch(0.75 0.18 80);
            --ring: oklch(0.65 0.25 260);
        }

        *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
        html, body { height: 100%; margin: 0; padding: 0; }

        body {
            font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
            background-color: var(--background);
            color: var(--foreground);
            -webkit-font-smoothing: antialiased;
            -moz-osx-font-smoothing: grayscale;
            display: flex;
            min-height: 100vh;
            align-items: center;
            justify-content: center;
        }

        .db90-card {
            width: 100%;
            max-width: 28rem;
            background-color: var(--card);
            border: 1px solid var(--border);
            border-radius: 0.75rem;
            padding: 1.5rem;
            margin: 1.5rem;
        }

        .db90-card-header {
            text-align: center;
            margin-bottom: 1.5rem;
        }

        .db90-logo {
            display: flex;
            width: 3rem;
            height: 3rem;
            margin: 0 auto 1rem;
            align-items: center;
            justify-content: center;
            border-radius: 0.75rem;
            background: linear-gradient(to bottom right, var(--primary), oklch(from var(--primary) l c h / 70%));
        }

        .db90-logo-text {
            font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, monospace;
            font-size: 1.125rem;
            font-weight: 700;
            color: var(--primary-foreground);
        }

        .db90-brand-title {
            font-size: 1.25rem;
            font-weight: 600;
            letter-spacing: -0.025em;
            color: var(--foreground);
            line-height: 1.2;
            margin-bottom: 0.25rem;
        }

        .db90-brand-subtitle {
            font-size: 0.75rem;
            color: var(--muted-foreground);
            line-height: 1.4;
        }

        .db90-message {
            padding: 1rem;
            border-radius: 0.5rem;
            font-size: 0.875rem;
            margin-bottom: 1.5rem;
            background-color: oklch(from var(--warning) l c h / 10%);
            border: 1px solid oklch(from var(--warning) l c h / 40%);
            color: var(--foreground);
        }

        .db90-message p { margin: 0; line-height: 1.5; }

        .db90-actions {
            display: flex;
            flex-direction: column;
            gap: 0.75rem;
        }

        .db90-restart-button {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 100%;
            height: 2.25rem;
            padding: 0.5rem 1rem;
            background-color: var(--primary);
            border: none;
            border-radius: 0.375rem;
            color: var(--primary-foreground);
            font-size: 0.875rem;
            font-weight: 500;
            text-decoration: none;
            cursor: pointer;
            transition: background-color 0.2s;
        }

        .db90-restart-button:hover {
            background-color: oklch(from var(--primary) l c h / 90%);
            text-decoration: none;
            color: var(--primary-foreground);
        }

        .db90-continue-link {
            display: inline-block;
            font-size: 0.875rem;
            color: var(--muted-foreground);
            text-decoration: none;
            text-align: center;
            width: 100%;
        }

        .db90-continue-link:hover { text-decoration: underline; color: var(--foreground); }
    </style>
</head>
<body>
    <div class="db90-card">
        <div class="db90-card-header">
            <div class="db90-logo">
                <span class="db90-logo-text">AI</span>
            </div>
            <h1 class="db90-brand-title">Aixle Insights</h1>
            <p class="db90-brand-subtitle">AI Tool Analytics</p>
        </div>

        <div class="db90-message">
            <p>Your login attempt timed out. Please sign in again to continue.</p>
        </div>

        <div class="db90-actions">
            <a id="loginRestartLink" class="db90-restart-button" href="${url.loginRestartFlowUrl}">
                Sign in again
            </a>
            <a id="loginContinueLink" class="db90-continue-link" href="${url.loginAction}">
                Try to continue previous session
            </a>
        </div>
    </div>
</body>
</html>
