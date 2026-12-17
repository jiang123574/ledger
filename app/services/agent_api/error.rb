module AgentApi
  class Error < StandardError
    attr_reader :code, :status, :details

    def initialize(code, message, status:, details: nil)
      super(message)
      @code = code.to_s
      @status = status
      @details = details
    end

    def as_json(*)
      { code: code, message: message, details: details }.compact
    end
  end
end
