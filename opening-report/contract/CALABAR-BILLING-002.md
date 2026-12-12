# CALABAR-BILLING-002: Stripe checkout and portal

Surface: API with stubbed provider HTTP.
Needs: authenticated user and Stripe test configuration.
Behavior: Checkout and portal calls use official Stripe HTTPS endpoints, include the server-mapped user/customer and configured return URLs, and return provider URLs. Missing configuration fails 503 without network calls. No card data is accepted by the application.
Evidence: Stubbed request method/path/form fields and real adapter response traces.
