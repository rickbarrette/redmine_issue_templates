# frozen_string_literal: true

require_relative '../spec_helper'
require File.expand_path(File.dirname(__FILE__) + '/../support/controller_helper')

RSpec.configure do |c|
  c.include ControllerHelper
end

# Who may see and change templates: global ones only admins, a project's only with permission in that project
RSpec.describe 'Template access', type: :request do
  let(:tracker) { FactoryBot.create(:tracker, :with_default_status) }
  let(:project) { FactoryBot.create(:project, trackers: [tracker], enabled_module_names: %w[issue_tracking issue_templates]) }
  let(:private_project) do
    FactoryBot.create(:project, trackers: [tracker], is_public: false, enabled_module_names: %w[issue_tracking issue_templates])
  end
  let(:editor_role) { FactoryBot.create(:role, :issue_templates_editor) }
  let(:viewer_role) { FactoryBot.create(:role, :issue_templates_viewer) }
  let(:user) { FactoryBot.create(:user, login: 'template-user', password: 'password', language: 'en', admin: false) }
  let(:admin) { FactoryBot.create(:user, login: 'template-admin', password: 'password', language: 'en', admin: true) }

  # Redmine's built-in groups, which the specs' database cleaner removes; needed to look up a visitor's roles
  before do
    GroupAnonymous.load_instance
    GroupNonMember.load_instance
  end

  def join(target, role)
    FactoryBot.create(:member, roles: [role], principal: user, project: target)
  end

  def log_in(who = user)
    login_request(who.login, 'password')
  end

  def note_template(attributes = {})
    NoteTemplate.create!({ name: 'Private note', description: 'Private text', project: private_project, tracker: tracker,
                           author: admin, visibility: 'open', enabled: false }.merge(attributes))
  end

  describe 'global templates' do
    let(:issue_params) { { global_issue_template: { title: 'New one', tracker_id: tracker.id, description: 'Text' } } }
    let(:note_params) { { global_note_template: { name: 'New one', tracker_id: tracker.id, description: 'Text', visibility: 'open' } } }
    let!(:issue_template) do
      GlobalIssueTemplate.create!(title: 'Global', tracker: tracker, description: 'Text', author: admin, enabled: false)
    end
    let!(:note) do
      GlobalNoteTemplate.create!(name: 'Global', tracker: tracker, description: 'Text', author: admin, enabled: false, visibility: 'open')
    end

    def try_everything
      post global_issue_templates_path, params: issue_params
      yield
      put global_issue_template_path(issue_template), params: { global_issue_template: { title: 'Changed' } }
      yield
      delete global_issue_template_path(issue_template)
      yield
      post global_note_templates_path, params: note_params
      yield
      put global_note_template_path(note), params: { global_note_template: { name: 'Changed' } }
      yield
      delete global_note_template_path(note)
      yield
      expect(GlobalIssueTemplate.pluck(:title)).to eq ['Global']
      expect(GlobalNoteTemplate.pluck(:name)).to eq ['Global']
    end

    it 'sends a visitor to the login page' do
      try_everything { expect(response.location).to include '/login' }
    end

    it 'refuses a user who is not an admin, even with template permissions' do
      join(project, editor_role)
      log_in
      try_everything { expect(response).to have_http_status :forbidden }
    end

    it 'lets an admin create, change and delete them' do
      log_in admin
      post global_issue_templates_path, params: issue_params
      post global_note_templates_path, params: note_params
      expect(GlobalIssueTemplate.pluck(:title)).to include 'New one'
      expect(GlobalNoteTemplate.pluck(:name)).to include 'New one'

      put global_issue_template_path(issue_template), params: { global_issue_template: { title: 'Changed' } }
      put global_note_template_path(note), params: { global_note_template: { name: 'Changed' } }
      expect(issue_template.reload.title).to eq 'Changed'
      expect(note.reload.name).to eq 'Changed'

      delete global_issue_template_path(issue_template)
      delete global_note_template_path(note)
      expect(GlobalIssueTemplate.exists?(issue_template.id)).to be false
      expect(GlobalNoteTemplate.exists?(note.id)).to be false
    end
  end

  describe 'a template of another project' do
    let!(:template) do
      FactoryBot.create(:issue_template, title: 'Private', description: 'Private text', project: private_project, tracker: tracker,
                                         enabled: false, enabled_sharing: false)
    end

    before { join(project, editor_role) }

    it 'is not found through a project the user may edit' do
      log_in
      get project_issue_template_path(project, template)
      expect(response).to have_http_status :not_found
      expect(response.body).not_to include 'Private text'

      put project_issue_template_path(project, template), params: { issue_template: { description: 'Changed' } }
      expect(response).to have_http_status :not_found
      expect(template.reload.description).to eq 'Private text'

      delete project_issue_template_path(project, template)
      expect(response).to have_http_status :not_found
      expect(IssueTemplate.exists?(template.id)).to be true

      get new_project_issue_template_path(project, copy_from: template.id)
      expect(response).to have_http_status :not_found
    end

    it 'is not found for note templates either' do
      note = note_template
      log_in
      get project_note_template_path(project, note)
      expect(response).to have_http_status :not_found
      put project_note_template_path(project, note), params: { note_template: { description: 'Changed' } }
      expect(note.reload.description).to eq 'Private text'
      delete project_note_template_path(project, note)
      expect(NoteTemplate.exists?(note.id)).to be true
    end

    it 'can be read, but not changed, by someone who only views its project' do
      join(private_project, viewer_role)
      log_in
      get project_issue_template_path(project, template)
      expect(response).to have_http_status :ok
      get new_project_issue_template_path(project, copy_from: template.id)
      expect(response).to have_http_status :ok
      put project_issue_template_path(project, template), params: { issue_template: { description: 'Changed' } }
      expect(response).to have_http_status :not_found
      expect(template.reload.description).to eq 'Private text'
    end

    it 'is not loaded or listed' do
      template.update_column(:enabled, true)
      note = note_template(enabled: true)
      log_in
      post load_issue_templates_path, params: { template_id: template.id }
      expect(response).to have_http_status :not_found
      post load_note_templates_path, params: { note_template: { note_template_id: note.id } }
      expect(response).to have_http_status :not_found

      %i[set_pulldown list_templates].each do |action|
        url = public_send("#{action}_project_issue_templates_path", project)
        query = { issue_tracker_id: tracker.id, issue_project_id: private_project.id }
        action == :set_pulldown ? post(url, params: query) : get(url, params: query)
        expect(response).to have_http_status :ok
        expect(response.body).not_to include 'Private'
      end
    end

    it 'is loaded and listed with permission there' do
      template.update_column(:enabled, true)
      join(private_project, viewer_role)
      log_in
      post load_issue_templates_path, params: { template_id: template.id }
      expect(response.body).to include 'Private text'
      get list_templates_project_issue_templates_path(project), params: { issue_tracker_id: tracker.id, issue_project_id: private_project.id }
      expect(response.body).to include 'Private'
    end
  end

  describe 'loading' do
    it 'needs an account with permission' do
      template = FactoryBot.create(:issue_template, project: project, tracker: tracker)
      global = GlobalIssueTemplate.create!(title: 'Global', tracker: tracker, description: 'Text', author: admin, enabled: true, projects: [project])
      post load_issue_templates_path, params: { template_id: template.id }
      expect(response).to have_http_status :not_found
      post load_issue_templates_path, params: { template_id: global.id, template_type: 'global' }
      expect(response).to have_http_status :not_found
    end

    it 'includes a template shared with a subproject, only while it is shared' do
      child = FactoryBot.create(:project, trackers: [tracker], enabled_module_names: %w[issue_tracking issue_templates])
      child.set_parent!(private_project)
      IssueTemplateSetting.find_or_create(child.id).update!(inherit_templates: true)
      template = FactoryBot.create(:issue_template, description: 'Shared text', project: private_project, tracker: tracker)
      join(child, viewer_role)
      log_in
      post load_issue_templates_path, params: { template_id: template.id }
      expect(response.body).to include 'Shared text'

      template.update!(enabled_sharing: false)
      post load_issue_templates_path, params: { template_id: template.id }
      expect(response).to have_http_status :not_found
    end

    it 'includes a global template of one of the user\'s projects' do
      join(project, viewer_role)
      mine = GlobalIssueTemplate.create!(title: 'Mine', tracker: tracker, description: 'Text', author: admin, enabled: true, projects: [project])
      other = GlobalIssueTemplate.create!(title: 'Other', tracker: tracker, description: 'Text', author: admin, enabled: true, projects: [private_project])
      note = GlobalNoteTemplate.create!(name: 'Global note', tracker: tracker, description: 'Note text', author: admin, enabled: true, visibility: 'open')
      log_in
      post load_issue_templates_path, params: { template_id: mine.id, template_type: 'global' }
      expect(response).to have_http_status :ok
      post load_issue_templates_path, params: { template_id: other.id, template_type: 'global' }
      expect(response).to have_http_status :not_found

      params = { note_template_id: note.id, template_type: 'global' }
      post load_note_templates_path, params: { note_template: params.merge(project_id: project.id) }
      expect(response.body).to include 'Note text'
      post load_note_templates_path, params: { note_template: params.merge(project_id: private_project.id) }
      expect(response).to have_http_status :not_found
    end
  end

  describe 'selectable fields' do
    around do |example|
      Setting.plugin_redmine_issue_templates = Setting.plugin_redmine_issue_templates.merge('enable_builtin_fields' => 'true')
      example.run
    ensure
      Setting.where(name: 'plugin_redmine_issue_templates').delete_all
      Setting.clear_cache
    end

    it 'are only for those who edit templates in the project' do
      join(project, editor_role)
      log_in
      get load_selectable_fields_issue_templates_path, params: { tracker_id: tracker.id, project_id: project.id }
      expect(response.body).to include 'issue_status_id'
      get load_selectable_fields_issue_templates_path, params: { tracker_id: tracker.id, project_id: private_project.id }
      expect(response).to have_http_status :forbidden
      get load_selectable_fields_issue_templates_path, params: { tracker_id: tracker.id }
      expect(response).to have_http_status :forbidden
    end
  end

  describe 'the related link' do
    let(:template) { FactoryBot.build(:issue_template, project: project, tracker: tracker) }

    it 'must be a web address' do
      ['javascript:alert(1)', "javascript:alert('https://example.net')", "https://example.net/\njavascript:alert(1)"].each do |link|
        template.related_link = link
        expect(template).not_to be_valid
      end
      ['', 'https://example.net/a?b=1#c', 'HTTP://example.net'].each do |link|
        template.related_link = link
        expect(template).to be_valid
      end
    end

    it 'is not shown or loaded when an older template holds something else' do
      template.save!
      template.update_column(:related_link, 'javascript:alert(1)')
      join(project, viewer_role)
      log_in
      get project_issue_templates_path(project)
      expect(response).to have_http_status :ok
      expect(response.body).not_to include 'href="javascript:alert'
      get list_templates_project_issue_templates_path(project), params: { issue_tracker_id: tracker.id }
      expect(response.body).not_to include 'href="javascript:alert'
      post load_issue_templates_path, params: { template_id: template.id }
      expect(JSON.parse(response.body)['issue_template']['related_link']).to be_nil
    end
  end
end
