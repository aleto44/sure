# This fork removed the OpenAI integration (and the ruby-openai gem) to save memory: Alex's AI help runs outside
# Sure. This placeholder keeps the many "is OpenAI set up?" checks answering no.
class Provider::Openai
  DEFAULT_REQUEST_TIMEOUT = 60
  MIN_REQUEST_TIMEOUT = 1

  def self.configured? = false
  def self.effective_model = nil
  def self.request_timeout = DEFAULT_REQUEST_TIMEOUT
  def self.native_pdf_completion_limit?(**) = false
  def self.extra_headers = {}
  def self.custom_endpoint?(_uri_base) = false
  def self.hosted_endpoint?(_uri_base) = false
end
