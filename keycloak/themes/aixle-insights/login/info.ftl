<!DOCTYPE html>
<html lang="en" class="dark">
<head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="robots" content="noindex, nofollow">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Aixle Insights</title>
    <#--
      Resolve app base: client.baseUrl → realm attribute frontendUrl → theme properties.appBaseUrl.
      Mirrors login-oauth2-device-verify-user-code.ftl so the back-link always lands on the app.
    -->
    <#assign appBase = properties.appBaseUrl!"http://localhost:5173">
    <#if client?? && client.baseUrl?has_content>
      <#assign appBase = client.baseUrl>
    <#else>
      <#attempt>
        <#assign realmFrontendUrl = realm.getAttribute("frontendUrl")!"">
        <#if realmFrontendUrl?has_content>
          <#assign appBase = realmFrontendUrl>
        </#if>
      <#recover>
        <#-- RealmBean may not expose getAttribute in all Keycloak versions -->
      </#attempt>
    </#if>
    <#assign appBase = appBase?replace("/$", "", "r")>
    <#-- Auto-redirect for required-action completion flows (email verification, etc.) -->
    <#if pageRedirectUri?has_content>
        <meta http-equiv="refresh" content="0; url=${pageRedirectUri}">
        <script>window.location.replace("${pageRedirectUri?js_string?no_esc}")</script>
    </#if>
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
            background-color: oklch(from var(--primary) l c h / 10%);
            border: 1px solid oklch(from var(--primary) l c h / 30%);
            color: var(--foreground);
        }

        .db90-message p { margin: 0; line-height: 1.5; }

        .db90-back-link {
            display: inline-block;
            margin-top: 1rem;
            font-size: 0.875rem;
            color: var(--primary);
            text-decoration: none;
            text-align: center;
            width: 100%;
        }

        .db90-back-link:hover { text-decoration: underline; }
    </style>
</head>
<body>
    <div class="db90-card">
        <div class="db90-card-header">
            <div class="db90-logo">
                <span class="db90-logo-text">AI</span>
            </div>
            <#-- Product name must be visible (AIX-827); never fall back to realm id. -->
            <h1 class="db90-brand-title">Aixle Insights</h1>
            <p class="db90-brand-subtitle">AI Tool Analytics</p>
        </div>

        <#if message?has_content>
            <div class="db90-message">
                <p>${kcSanitize(message.summary)?no_esc}</p>
            </div>
        </#if>

        <#-- actionUri is set by required-action flows (TOTP setup, update-profile) that need a forward step. -->
        <#if actionUri?has_content>
            <a id="continueAction" class="db90-back-link" href="${actionUri}">
                Continue &rarr;
            </a>
        </#if>

        <#-- skipLink is always defined in Keycloak 17+; default false if absent on older builds. -->
        <#if !(skipLink!false)>
            <a id="backToApplication" class="db90-back-link" href="${appBase}">
                &larr; Back to application
            </a>
        </#if>
    </div>
</body>
</html>
