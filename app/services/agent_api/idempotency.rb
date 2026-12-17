module AgentApi
  module Idempotency
    KEY_PATTERN = /\A[\x21-\x7E]{1,200}\z/

    module_function

    def validate_key!(key)
      if key.blank?
        raise Error.new("missing_idempotency_key", "写请求必须提供 Idempotency-Key 请求头", status: 400)
      end
      return if key.is_a?(String) && KEY_PATTERN.match?(key)

      raise Error.new(
        "invalid_idempotency_key",
        "Idempotency-Key 必须为 1-200 个可见 ASCII 字符",
        status: 400
      )
    end

    def fingerprint(payload)
      Digest::SHA256.hexdigest(JSON.generate(canonicalize(payload)))
    end

    def canonicalize(value)
      case value
      when Hash
        value.keys.map(&:to_s).sort.each_with_object({}) do |key, result|
          original_key = value.key?(key) ? key : value.keys.find { |candidate| candidate.to_s == key }
          result[key] = canonicalize(value[original_key])
        end
      when Array
        value.map { |item| canonicalize(item) }
      else
        value
      end
    end
  end
end
