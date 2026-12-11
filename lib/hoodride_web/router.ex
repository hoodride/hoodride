defmodule HoodrideWeb.Router do
  use HoodrideWeb, :router
  import Phoenix.LiveDashboard.Router

  # every HTTP endpoint: who is signed in — decided on the server
  # (HoodrideWeb.Auth) — then its budget, per account or per address
  # (HoodrideWeb.HttpBudget)
  pipeline :api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug HoodrideWeb.CurrentUser
    plug HoodrideWeb.HttpBudget
    # the tab shows the account signed in (HoodrideWeb.SameUser) — after the
    # budget, so a refused request still spends it
    plug HoodrideWeb.SameUser
  end

  # requests that change something: from Hood Ride's own pages only
  # (HoodrideWeb.CrossOrigin) — after :api, so a refused one still spends
  # its budget
  pipeline :own_pages do
    plug HoodrideWeb.CrossOrigin
  end

  # sign-in (/auth/*): its OWN budget, so it can't use up the app's
  # (AuthController has the refresh and failed-code limits)
  pipeline :session do
    plug :fetch_session
    plug HoodrideWeb.CurrentUser
    plug HoodrideWeb.HttpBudget, config: :sign_in_budget, name: :sign_in, by: :address
  end

  # one chat's messages when it's opened (light reload): its OWN budget, so
  # opening chats never uses up what /api/state needs; the tab's account
  # checked (HoodrideWeb.SameUser)
  pipeline :chat_api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug HoodrideWeb.CurrentUser
    plug HoodrideWeb.HttpBudget, config: :chat_budget, name: :chat
    plug HoodrideWeb.SameUser
  end

  # profile photos (HoodrideWeb.AvatarController): signed-in only, with
  # their own budget
  pipeline :avatar do
    plug :fetch_session
    plug HoodrideWeb.CurrentUser
    plug HoodrideWeb.HttpBudget, config: :avatar_budget, name: :avatar
  end

  scope "/avatars", HoodrideWeb do
    pipe_through :avatar

    get "/:name", AvatarController, :show
  end

  # (matched before the scope below: its catch-all comes last)
  scope "/api", HoodrideWeb do
    pipe_through [:api, :own_pages]

    post "/logout", AuthController, :logout
    post "/terms/accept", AuthController, :accept_terms
    post "/account/delete", AuthController, :delete_account
    post "/car", CarController, :update
    post "/payments", CarController, :payments
    post "/dev_login", AuthController, :dev_login
  end

  # (matched before the scope below: its catch-all comes last)
  scope "/api", HoodrideWeb do
    pipe_through :chat_api

    get "/chat", AuthController, :chat
    # the chat list's next page (owner, 2026-11-14)
    get "/chats", AuthController, :chats
    # the people you blocked (owner, 2026-11-15)
    get "/blocks", AuthController, :blocks
  end

  scope "/api", HoodrideWeb do
    pipe_through :api

    get "/me", AuthController, :me
    # the deploy's own check: can the database be WRITTEN? (HoodrideWeb.Health)
    get "/health", HealthController, :show
    get "/state", AuthController, :state
    get "/socket_token", AuthController, :socket_token
    get "/car", CarController, :show
    # what the Content-Security-Policy blocked (HoodrideWeb.CSP) — the
    # browser sends these itself (Safari with `Origin: null`): not checked
    # by :own_pages, and they change nothing
    post "/csp-report", CspReportController, :create
    # the app's own error reports (priv/static/errors.js): WHAT broke, never
    # who — they change nothing (HoodrideWeb.ClientErrorController)
    post "/client-error", ClientErrorController, :create
    match :*, "/*path", AuthController, :not_found
  end

  scope "/auth", HoodrideWeb do
    pipe_through :session

    get "/:provider", AuthController, :request
    get "/:provider/callback", AuthController, :callback
  end

  # the sign-in's Turnstile pass, POSTed as JSON (never in the address,
  # which ends up in logs) — from Hood Ride's own pages only
  scope "/auth", HoodrideWeb do
    pipe_through [:session, :own_pages]

    post "/start", AuthController, :checked_start
  end

  # the admin panel (owner, 2026-12-10): pages made on the server, with
  # Phoenix's forgery token on every form (protect_from_forgery — the
  # session's token, checked on each POST); never kept by a browser
  pipeline :admin_page do
    plug :accepts, ["html"]
    # the admin's forms are plain HTML forms (an encoded body): read HERE
    # only, and small — the rest of the app stays JSON-only (Endpoint's
    # Plug.Parsers passes this body on unread)
    plug Plug.Parsers,
      parsers: [:urlencoded],
      pass: ["*/*"],
      length: Hoodride.Limits.admin_form_bytes()
    plug :fetch_session
    plug HoodrideWeb.CurrentUser
    plug HoodrideWeb.HttpBudget
    plug :protect_from_forgery
  end

  # …and what only an open admin time may reach (HoodrideWeb.AdminAuth),
  # with this page's own CSP nonce for LiveDashboard (HoodrideWeb.AdminCsp)
  pipeline :admin_only do
    plug HoodrideWeb.AdminAuth
    plug HoodrideWeb.AdminCsp
  end

  scope "/admin", HoodrideWeb do
    pipe_through :admin_page

    get "/", AdminController, :index
    get "/claim", AdminController, :claim
    post "/sign-out", AdminController, :sign_out
  end

  scope "/admin", HoodrideWeb do
    pipe_through [:admin_page, :admin_only]

    post "/currency", AdminController, :currency
    get "/log", AdminController, :log
  end

  # the server dashboard: the Phoenix team's LiveDashboard — its page behind
  # the admin pipeline, its live connection checked by the same rule at its
  # start (on_mount — the official README: "put authentication in front
  # of it"). Its own scope: the dashboard's modules aren't HoodrideWeb's
  scope "/admin" do
    pipe_through [:admin_page, :admin_only]

    live_dashboard "/dashboard",
      metrics: HoodrideWeb.Telemetry,
      on_mount: HoodrideWeb.AdminAuth,
      csp_nonce_assign_key: :csp_nonce,
      # (its log stream needs a plug in the endpoint the app doesn't run)
      request_logger: false,
      # "← Admin" in its menu: back to the panel (HoodrideWeb.DashboardBackPage)
      additional_pages: [admin: HoodrideWeb.DashboardBackPage]
  end

  # the PWA itself. Any other path: the app too — typos and stray links
  # land on the map — but with a real 404 (it doesn't exist: Google's
  # guidance; PageController.not_found). /index.html is real: the offline
  # copy downloads it (sw.js ASSETS)
  scope "/", HoodrideWeb do
    get "/", PageController, :index
    get "/index.html", PageController, :english_index
    get "/sw.js", PageController, :service_worker
    get "/privacy", PageController, :privacy
    get "/terms", PageController, :terms
    # every page's address, for search engines (robots.txt names it)
    get "/sitemap.xml", PageController, :sitemap
    # the crawl rules (priv/static/robots.txt) and the sitemap's full address
    get "/robots.txt", PageController, :robots
    # each language's own addresses (owner, 2026-11-05): /ja, /ja/privacy,
    # /ja/terms — a language that isn't switched on: not found
    get "/:lang", PageController, :lang_index
    get "/:lang/privacy", PageController, :lang_privacy
    get "/:lang/terms", PageController, :lang_terms
    get "/*path", PageController, :not_found
  end
end
