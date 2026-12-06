require "sidekiq/web"

Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  constraints ->(request) { Rails.env.development? && request.local? } do
    mount Sidekiq::Web => "/sidekiq"

    namespace :admin do
      get "/", to: redirect("admin/novels", status: 302), as: :root
      resources :novels, only: :index do
        resources :chapters, only: %i[index show] do
          post :publish, on: :member
        end
        resources :characters, :elements, :clues, only: %i[index show]
      end
    end

    scope "novel-browser", controller: :novel_browser, format: false, constraints: { book: /[^\/]+/ } do
      get "/", action: :index, as: :novel_browser
      get "books/:book", action: :book, as: :novel_browser_book
      get "books/:book/writing-tasks", action: :writing_log, as: :novel_browser_writing_log
      post "books/:book/writing-tasks", action: :create_writing_task, as: :novel_browser_writing_tasks
      get "books/:book/writing-tasks/:id", action: :writing_task, as: :novel_browser_writing_task
      get "books/:book/writing-tasks/:id/audit-logs", action: :writing_audit_logs, as: :novel_browser_writing_audit_logs
      post "books/:book/writing-tasks/:id/resume", action: :resume_writing_task, as: :resume_novel_browser_writing_task
      post "books/:book/summary-batches", action: :create_summary_batch, as: :novel_browser_summary_batches
      get "books/:book/summary-batches/:batch", action: :summary_batch, as: :novel_browser_summary_batch
      get "books/:book/chapters/:number", action: :chapter, as: :novel_browser_chapter
      get "books/:book/imported-chapters/:position", action: :imported_chapter,
        as: :novel_browser_imported_chapter, constraints: { position: /[1-9][0-9]*/ }
      scope "books/:book/imported-chapters/:position/rewrites", constraints: { position: /[1-9][0-9]*/ } do
        post "/", action: :create_imported_rewrite, as: :novel_browser_imported_rewrites
        get ":rewrite", action: :imported_rewrite, as: :novel_browser_imported_rewrite
        post ":rewrite/rescore", action: :rescore_imported_rewrite, as: :rescore_novel_browser_imported_rewrite
      end
      post "books/:book/chapters/:number/:version/approval", action: :approve_manuscript,
        as: :novel_browser_manuscript_approval, constraints: { version: /summary|content|short/ }
      post "books/:book/chapters/:number/content/import", action: :import_chapter,
        as: :novel_browser_chapter_import
      post "books/:book/chapters/:number/content/generations", action: :create_content_generation,
        as: :novel_browser_content_generations
      get "books/:book/chapters/:number/content/generations/:generation", action: :content_generation,
        as: :novel_browser_content_generation
      scope "books/:book/chapters/:number/:version/rewrites", constraints: { version: /summary|content/ } do
        post "/", action: :create_manuscript_rewrite, as: :novel_browser_manuscript_rewrites
        get ":rewrite", action: :manuscript_rewrite, as: :novel_browser_manuscript_rewrite
        post ":rewrite/apply", action: :apply_manuscript_rewrite, as: :apply_novel_browser_manuscript_rewrite
        post ":rewrite/discard", action: :discard_manuscript_rewrite, as: :discard_novel_browser_manuscript_rewrite
      end
      get "books/:book/documents/:document", action: :document, as: :novel_browser_document
    end
  end

  # Defines the root path route ("/")
  # root "posts#index"
end
