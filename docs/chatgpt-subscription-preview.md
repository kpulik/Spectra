# Experimental ChatGPT subscription integration

This branch is a development preview and is not part of the current Spectra download or update channel. It adds an optional, separate ChatGPT browser sign-in to Spectra AI. The standard providers are still available.

The integration keeps its account credentials in the macOS Keychain and requires approval of the exact outgoing assistant request. Tests cover authentication and request handling with generated or mock data. A live account sign-in and live inference request have not been verified. Whether a given account is eligible depends on OpenAI’s plan, app, and workspace permissions.

[OpenAI integration documentation](https://developers.openai.com/siwc/token-sharing-open-source)
