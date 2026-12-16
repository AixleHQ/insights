<#import "template.ftl" as layout>
<#--
  Login page body. The shell (wordmark, card, alert block, footer) lives in template.ftl.
  Wrong password, unknown user and a temporarily locked account all show the same
  "Invalid email or password." copy so the page does not reveal account state.
-->
<@layout.registrationLayout displayMessage=!messagesPerField.existsError('username','password'); section>
    <#if section = "header">
        ${msg("loginTitle")}
    <#elseif section = "form">
        <p class="aixle-card-subtitle">${msg("loginSubtitle")}</p>

        <#if messagesPerField.existsError('username','password')>
            <div class="aixle-alert aixle-alert-error" role="alert">
                <p id="input-error">${kcSanitize(messagesPerField.getFirstError('username','password'))?no_esc}</p>
            </div>
        </#if>

        <#if realm.password && social?? && social.providers?? && social.providers?size gt 0>
            <div class="aixle-social-providers">
                <#list social.providers as p>
                    <a id="social-${p.alias}" class="aixle-social-button" href="${p.loginUrl}">
                        <#if p.alias?lower_case?contains("google")>
                            <svg class="aixle-google-icon" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
                                <path d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z" fill="#4285F4"/>
                                <path d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z" fill="#34A853"/>
                                <path d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.07H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.93l2.85-2.22.81-.62z" fill="#FBBC05"/>
                                <path d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.07l3.66 2.84c.87-2.6 3.3-4.53 6.16-4.53z" fill="#EA4335"/>
                            </svg>
                            <span>Continue with Google</span>
                        <#else>
                            <span>${p.displayName!}</span>
                        </#if>
                    </a>
                </#list>
            </div>

            <div class="aixle-divider"><span>Or continue with email</span></div>
        </#if>

        <#if realm.password>
            <form id="kc-form-login" onsubmit="login.disabled = true; return true;" action="${url.loginAction}" method="post" class="aixle-form">
                <div class="aixle-form-group">
                    <label for="username" class="aixle-label">${msg("username")}</label>
                    <input tabindex="1" id="username" name="username" value="${(login.username!'')}" type="text" autofocus
                           autocomplete="email" placeholder="you@company.com" class="aixle-input"
                           aria-invalid="<#if messagesPerField.existsError('username','password')>true<#else>false</#if>" />
                </div>

                <div class="aixle-form-group">
                    <label for="password" class="aixle-label">${msg("password")}</label>
                    <input tabindex="2" id="password" name="password" type="password" autocomplete="current-password"
                           placeholder="••••••••" class="aixle-input"
                           aria-invalid="<#if messagesPerField.existsError('username','password')>true<#else>false</#if>" />
                </div>

                <div class="aixle-form-options">
                    <#if realm.rememberMe && !usernameEditDisabled??>
                        <div class="aixle-checkbox-row">
                            <input tabindex="3" id="rememberMe" name="rememberMe" type="checkbox" <#if login.rememberMe??>checked</#if>>
                            <label for="rememberMe">${msg("rememberMe")}</label>
                        </div>
                    </#if>
                    <#if realm.resetPasswordAllowed>
                        <a tabindex="5" id="kc-forgot-password" class="aixle-link" href="${url.loginResetCredentialsUrl}">${msg("doForgotPassword")}</a>
                    </#if>
                </div>

                <div class="aixle-form-actions">
                    <input type="hidden" id="id-hidden-input" name="credentialId" <#if auth.selectedCredential?has_content>value="${auth.selectedCredential}"</#if>/>
                    <button tabindex="4" name="login" id="kc-login" type="submit" class="aixle-button aixle-button-primary aixle-button-block">${msg("doLogIn")}</button>
                </div>
            </form>
        </#if>
    </#if>
</@layout.registrationLayout>
