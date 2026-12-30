# frozen_string_literal: true

# Modified by Bennett Legal on 2026-12-30: JUD can send the finished pages of a one-off agreement.

module Api
  class TemplatesCloneController < ApiBaseController
    load_and_authorize_resource :template

    def create
      authorize!(:create, @template)

      return create_from_bennett_pdf if params.key?(:bennett_pdf)

      ActiveRecord::Associations::Preloader.new(
        records: [@template],
        associations: [{ schema_documents: :preview_images_attachments }]
      ).call

      cloned_template = Templates::Clone.call(
        @template,
        author: current_user,
        name: params[:name],
        external_id: params[:external_id].presence || params[:application_key],
        folder_name: params[:folder_name]
      )

      cloned_template.source = :api

      schema_documents = Templates::CloneAttachments.call(template: cloned_template,
                                                          original_template: @template,
                                                          documents: params[:documents])

      Templates.maybe_assign_access(cloned_template)

      cloned_template.save!

      WebhookUrls.enqueue_events(cloned_template, 'template.created')

      SearchEntries.enqueue_reindex(cloned_template)

      render json: Templates::SerializeForApi.call(cloned_template, schema_documents:)
    end

    private

    def create_from_bennett_pdf
      template = BennettPdfTemplate.create!(@template, params, author: current_user)

      WebhookUrls.enqueue_events(template, 'template.created')

      SearchEntries.enqueue_reindex(template)

      render json: Templates::SerializeForApi.call(template)
    rescue BennettPdfTemplate::Invalid, ActionController::ParameterMissing => e
      render json: { error: e.message }, status: :unprocessable_content
    end
  end
end
