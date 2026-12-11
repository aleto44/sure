class PwaController < ApplicationController
  skip_authentication
  skip_forgery_protection

  def manifest
    # Force JSON format to avoid MissingTemplate errors when browsers request /manifest
    # with HTML Accept headers (Safari Mobile does this for PWA manifest discovery)
    render "pwa/manifest", formats: [ :json ], content_type: "application/manifest+json"
  end

  def service_worker
    # Explicitly render JS template to avoid format negotiation issues
    render "pwa/service-worker", formats: [ :js ], content_type: "application/javascript"
  end
  # Renders app/views/pwa/service-worker.js with content type application/javascript

  # The deployed commit, which open pages compare with their own to offer an update
  # (app_update_controller.js). Never cached, so a resumed app sees a deploy at once.
  def version
    response.headers["Cache-Control"] = "no-store"
    render json: { commit: Sure.commit_sha }
  end
end
