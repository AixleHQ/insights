<#--
  Aixle Insights layout shared by every Keycloak page an end user can reach (login,
  reset password, update password, verify email, expired page, error, logout confirm,
  info, TOTP, ...). Inherited pages from the parent theme call this macro, so they pick
  up the branding without a per-page copy.
  Layout mirrors the app's own login screen (packages/web AuthLayout): centered
  "Aixle Insights" wordmark, a card, and an "Aixle Insights © 2026" footer.
-->
<#macro registrationLayout bodyClass="" displayInfo=false displayMessage=true displayRequiredFields=false>
<!DOCTYPE html>
<html lang="${(locale.currentLanguageTag)!'en'}" class="dark">
<head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="robots" content="noindex, nofollow">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Aixle Insights</title>
    <link rel="icon" href="${url.resourcesPath}/img/favicon.svg" type="image/svg+xml">
    <link rel="stylesheet" href="${url.resourcesPath}/css/login.css">
</head>
<body class="aixle-body ${bodyClass}">
    <div class="aixle-page">
        <header class="aixle-header">
            <p class="aixle-wordmark">Aixle Insights</p>
        </header>

        <main class="aixle-main">
            <div class="aixle-card">
                <div class="aixle-card-header">
                    <h1 id="kc-page-title" class="aixle-card-title"><#nested "header"></h1>
                </div>

                <div class="aixle-card-content">
                    <#if displayMessage && message?has_content && (message.type != 'warning' || !isAppInitiatedAction??)>
                        <div class="aixle-alert aixle-alert-${message.type}" role="alert">
                            <p>${kcSanitize(message.summary)?no_esc}</p>
                        </div>
                    </#if>

                    <#nested "form">

                    <#if auth?has_content && auth.showTryAnotherWayLink()>
                        <form id="kc-select-try-another-way-form" action="${url.loginAction}" method="post">
                            <input type="hidden" name="tryAnotherWay" value="on"/>
                            <a href="#" id="try-another-way" class="aixle-link"
                               onclick="document.forms['kc-select-try-another-way-form'].submit();return false;">${msg("doTryAnotherWay")}</a>
                        </form>
                    </#if>

                    <#if displayInfo>
                        <div id="kc-info" class="aixle-info">
                            <#nested "info">
                        </div>
                    </#if>
                </div>
            </div>
        </main>

        <footer class="aixle-footer">
            <p>Aixle Insights &copy; 2026</p>
        </footer>
    </div>
</body>
</html>
</#macro>
