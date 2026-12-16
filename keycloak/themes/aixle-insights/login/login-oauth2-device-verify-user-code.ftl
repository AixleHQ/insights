<#import "template.ftl" as layout>
<#--
  Keycloak loads login-oauth2-device-verify-user-code.ftl (NOT device.ftl).
  On invalid user_code, `client` is often unset — resolve app base from
  client.baseUrl → realm attribute frontendUrl → theme properties.appBaseUrl.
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
<#assign deviceErrorUrl = appBase + "/device?error=invalid_code">
<@layout.registrationLayout displayMessage=false; section>
    <#if section = "header">
        <#if message?has_content && message.type == "error">
            Redirecting&hellip;
        <#else>
            Authorize CLI Access
        </#if>
    <#elseif section = "form">
        <#if message?has_content && message.type == "error">
            <#-- Production Keycloak must have realm attribute frontendUrl set; without it
                 appBase falls back to the theme-level localhost default and this redirect
                 will point to localhost for non-JS browsers / bots. -->
            <meta http-equiv="refresh" content="0; url=${deviceErrorUrl}">
            <p class="aixle-card-subtitle">Taking you back to Aixle Insights</p>
        <#else>
            <p class="aixle-card-subtitle">@aixle/insights is requesting<br>access to your account</p>
        </#if>
        <#if message?has_content && message.type == "error">
            <p class="aixle-caption">If you are not redirected automatically,
                <a id="aixle-device-error-link" class="aixle-link" href="${deviceErrorUrl}">click here</a>.
            </p>
            <script>
                (function () {
                    var configured = "${deviceErrorUrl?js_string}";
                    var host = window.location.hostname;
                    var appOrigin = null;
                    if (host === "localhost" || host === "127.0.0.1") {
                        appOrigin = "http://localhost:5173";
                    } else if (host.indexOf("auth-staging") !== -1) {
                        appOrigin = "https://staging.insights.example.com";
                    }
                    // All other deployments rely on `configured` (derived from the
                    // realm frontendUrl attribute), which is operator-controlled and
                    // correct for any self-hosted instance.
                    var target = appOrigin
                        ? (appOrigin + "/device?error=invalid_code")
                        : configured;
                    var link = document.getElementById("aixle-device-error-link");
                    if (link) link.href = target;
                    window.location.replace(target);
                })();
            </script>
        <#else>
            <form id="kc-user-verify-device-user-code-form" action="${url.oauth2DeviceVerificationAction}" method="post" class="aixle-form">
                <div class="aixle-form-group">
                    <label for="device-user-code" class="aixle-label">Device Code</label>
                    <input
                        id="device-user-code"
                        name="device_user_code"
                        type="text"
                        value=""
                        placeholder="XXXX-XXXX"
                        autofocus
                        autocomplete="off"
                        spellcheck="false"
                        class="aixle-input"
                        dir="ltr"
                    />
                </div>
                <button type="submit" class="aixle-button aixle-button-primary aixle-button-block">
                    <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                        <path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/>
                    </svg>
                    Authorize Device
                </button>
            </form>
            <p class="aixle-caption">Only authorize devices you trust. This grants @aixle/insights CLI access to your account.</p>
        </#if>
    </#if>
</@layout.registrationLayout>
