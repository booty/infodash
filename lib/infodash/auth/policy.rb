# frozen_string_literal: true

module InfoDash
  module Auth
    class Policy
      def initialize(profile_links)
        @profile_links = profile_links
      end

      def authorize!(context, capability:, profile_id: nil, source_id: nil)
        allowed = context.capabilities.include?(capability)
        allowed &&= context.profiles.include?(profile_id) if profile_id
        if profile_id && source_id
          allowed &&= @profile_links.linked?(profile_id: profile_id, source_id: source_id)
        end

        raise Forbidden, "Insufficient grant" unless allowed

        true
      end
    end
  end
end
