<!DOCTYPE html>
<html lang="en" class="dark">
<head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="robots" content="noindex, nofollow">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Grant Access — Aixle Insights</title>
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
            --ring: oklch(0.65 0.25 260);
            --secondary: oklch(1 0 0 / 8%);
            --secondary-foreground: oklch(0.95 0 0);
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
            margin-bottom: 1rem;
        }

        .db90-card-title {
            font-size: 1rem;
            font-weight: 600;
            color: var(--card-foreground);
        }

        .db90-scopes {
            list-style: none;
            margin-bottom: 1.5rem;
            display: flex;
            flex-direction: column;
            gap: 0.5rem;
        }

        .db90-scope-item {
            display: flex;
            align-items: center;
            gap: 0.5rem;
            font-size: 0.875rem;
            color: var(--foreground);
        }

        .db90-scope-item::before {
            content: "";
            display: inline-block;
            width: 0.375rem;
            height: 0.375rem;
            border-radius: 50%;
            background-color: var(--primary);
            flex-shrink: 0;
        }

        .db90-actions {
            display: flex;
            gap: 0.75rem;
        }

        .db90-btn-primary {
            flex: 1;
            height: 2.75rem;
            padding: 0.5rem 1rem;
            background-color: var(--primary);
            border: none;
            border-radius: 0.375rem;
            color: var(--primary-foreground);
            font-size: 0.875rem;
            font-weight: 500;
            cursor: pointer;
            transition: background-color 0.2s;
        }

        .db90-btn-primary:hover { background-color: oklch(from var(--primary) l c h / 90%); }
        .db90-btn-primary:focus { outline: none; box-shadow: 0 0 0 3px oklch(from var(--ring) l c h / 50%); }

        .db90-btn-secondary {
            flex: 1;
            height: 2.75rem;
            padding: 0.5rem 1rem;
            background-color: var(--secondary);
            border: 1px solid var(--border);
            border-radius: 0.375rem;
            color: var(--secondary-foreground);
            font-size: 0.875rem;
            font-weight: 500;
            cursor: pointer;
            transition: background-color 0.2s;
        }

        .db90-btn-secondary:hover { background-color: oklch(from var(--secondary) l c h / 80%); }
        .db90-btn-secondary:focus { outline: none; box-shadow: 0 0 0 3px oklch(from var(--ring) l c h / 50%); }

        .db90-divider {
            height: 1px;
            background-color: var(--border);
            margin: 1.5rem 0;
        }
    </style>
</head>
<body>
    <div class="db90-card">
        <div class="db90-card-header">
            <div class="db90-logo">
                <span class="db90-logo-text">AI</span>
            </div>
            <#-- Product name must always be visible; never fall back to realm id (AIX-827). -->
            <h1 class="db90-brand-title">Aixle Insights</h1>
            <p class="db90-brand-subtitle">AI Tool Analytics</p>
            <h2 class="db90-card-title">${oauth.oauthGrantTitle!("Grant Access")}</h2>
        </div>

        <#if oauth.clientScopesRequested?has_content>
            <ul class="db90-scopes">
                <#list oauth.clientScopesRequested as scope>
                    <li class="db90-scope-item">${kcSanitize(msg(scope.consentScreenText)!scope.consentScreenText)?no_esc}</li>
                </#list>
            </ul>
        </#if>

        <div class="db90-divider"></div>

        <form action="${url.oauthAction}" method="POST" class="db90-actions">
            <input type="hidden" name="code" value="${oauth.code}">
            <button type="submit" name="accept" value="true" class="db90-btn-primary">Yes</button>
            <button type="submit" name="cancel" value="true" class="db90-btn-secondary">No</button>
        </form>
    </div>
</body>
</html>
