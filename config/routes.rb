Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  constraints ->(request) { Rails.env.development? && request.local? } do
    scope "novel-browser", controller: :novel_browser, format: false, constraints: { book: /[^\/]+/ } do
      get "/", action: :index, as: :novel_browser
      get "books/:book", action: :book, as: :novel_browser_book
      get "books/:book/chapters/:number", action: :chapter, as: :novel_browser_chapter
      post "books/:book/chapters/:number/:version/approval", action: :approve_manuscript,
        as: :novel_browser_manuscript_approval, constraints: { version: /summary|content|short/ }
      get "books/:book/documents/:document", action: :document, as: :novel_browser_document
    end
  end

  # Defines the root path route ("/")
  # root "posts#index"
end
