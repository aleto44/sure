# This fork removed the Anthropic integration (and the anthropic gem) to save memory: Alex's AI help runs outside
# Sure. This placeholder keeps the many "is Anthropic set up?" checks answering no.
class Provider::Anthropic
  def self.configured? = false
  def self.effective_model = nil
end
