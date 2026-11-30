# The in-app assistant's pages don't exist when the family's assistant is off
# (assistant type "mcp_only", e.g. ASSISTANT_TYPE=mcp_only).
module RequiresAssistant
  extend ActiveSupport::Concern

  included do
    before_action :require_assistant!
  end

  private
    def require_assistant!
      head :not_found unless Current.family&.assistant_enabled?
    end
end
