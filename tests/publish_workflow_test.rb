require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'yaml'

class PublishWorkflowTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  WORKFLOW = File.join(ROOT, '.github/workflows/build-and-publish.yml')
  STEPS = YAML.safe_load(File.read(WORKFLOW)).fetch('jobs').fetch('build-and-push').fetch('steps')
  RELEASE_TAG = 'v2.11.2-alternet1'

  def test_manual_dispatch_checks_out_the_requested_tag
    resolve = step('Resolve tag')
    checkout = step('Checkout')
    assert_operator STEPS.index(resolve), :<, STEPS.index(checkout)
    assert_equal '${{ inputs.tag }}', resolve.fetch('env').fetch('INPUT_TAG')
    assert_equal '${{ steps.resolve.outputs.checkout_ref }}', checkout.fetch('with').fetch('ref')
    assert_equal 0, checkout.fetch('with').fetch('fetch-depth')

    with_history do |directory|
      outputs = resolve_tag(directory, 'workflow_dispatch')
      assert_equal "refs/tags/#{RELEASE_TAG}", outputs.fetch('checkout_ref')
      assert_equal '2.11.2-alternet1', outputs.fetch('image_tag')
      git(directory, 'checkout', '--detach', outputs.fetch('checkout_ref'))
      assert_includes File.read(File.join(directory, 'Dockerfile')), 'ARG CADDY_VERSION=2.11.3'
    end
  end

  def test_tag_push_uses_the_triggering_commit
    with_history do |directory|
      commit = git(directory, 'rev-parse', "#{RELEASE_TAG}^{commit}")
      outputs = resolve_tag(directory, 'push', "refs/tags/#{RELEASE_TAG}", commit)
      assert_equal commit, outputs['checkout_ref']
      assert_equal '2.11.2-alternet1', outputs.fetch('image_tag')
    end
  end

  def test_trunk_ancestry_is_required_before_building
    check = STEPS.find { |entry| entry['name'] == 'Verify release tag' }
    assert check, 'the publish workflow must verify that the tag is on trunk'
    assert_operator STEPS.index(check), :>, STEPS.index(step('Checkout'))
    assert_operator STEPS.index(check), :<, STEPS.index(step('Set up QEMU'))

    with_history do |directory|
      git(directory, 'checkout', '--detach', RELEASE_TAG)
      output, status = run_check(check, directory)
      assert status.success?, output

      git(directory, 'checkout', '--detach', 'v2.11.2-alternet2')
      output, status = run_check(check, directory, '2.11.2-alternet2')
      refute status.success?
      assert_match(/not on trunk/, output)
    end
  end

  def test_legacy_release_accepts_the_requested_version
    with_history do |directory|
      outputs = resolve_tag(directory, 'workflow_dispatch')
      git(directory, 'checkout', '--detach', outputs.fetch('checkout_ref'))
      output, status = run_check(step('Verify release tag'), directory,
                                 outputs.fetch('image_tag'), outputs.fetch('upstream_version'))
      assert status.success?, output
    end
  end

  def test_publish_build_passes_the_resolved_caddy_version
    build_args = step('Build and push').fetch('with').fetch('build-args', '')
    assert_includes build_args.lines.map(&:strip), 'CADDY_VERSION=${{ steps.resolve.outputs.upstream_version }}'
  end

  def test_digest_pinned_release_requires_a_matching_version
    check = step('Verify release tag')

    with_history do |directory|
      git(directory, 'checkout', '--detach', 'refs/remotes/origin/trunk')
      output, status = run_check(check, directory, '2.11.4-alternet1', '2.11.4')
      assert status.success?, output

      output, status = run_check(check, directory)
      refute status.success?
      assert_match(/does not match.*Dockerfile/, output)
    end
  end

  def test_publish_actions_and_base_images_are_pinned
    actions = File.readlines(WORKFLOW).grep(/^\s*(?:- )?uses:/)
    refute_empty actions
    actions.each { |line| assert_match(/@[0-9a-f]{40}\s+# v\d/, line) }

    bases = File.readlines(File.join(ROOT, 'Dockerfile')).grep(/^\s*FROM\s/i)
    refute_empty bases
    bases.each { |line| assert_match(/@sha256:[0-9a-f]{64}(?:\s|$)/, line) }
  end

  private

  def step(name)
    STEPS.find { |entry| entry['name'] == name } || flunk("missing workflow step #{name}")
  end

  def resolve_tag(directory, event, ref = 'refs/heads/trunk', commit = '')
    output_file = File.join(directory, 'outputs')
    env = {
      'GITHUB_EVENT_NAME' => event, 'GITHUB_REF' => ref, 'GITHUB_SHA' => commit,
      'INPUT_TAG' => event == 'workflow_dispatch' ? RELEASE_TAG : '', 'GITHUB_OUTPUT' => output_file
    }
    output, status = Open3.capture2e(env, 'bash', '-e', '-c', step('Resolve tag').fetch('run'), chdir: directory)
    assert status.success?, output
    File.readlines(output_file, chomp: true).map { |line| line.split('=', 2) }.to_h
  end

  def run_check(check, directory, image_tag = '2.11.2-alternet1', version = '2.11.2')
    env = { 'IMAGE_TAG' => image_tag, 'UPSTREAM_VERSION' => version }
    Open3.capture2e(env, 'bash', '-e', '-c', check.fetch('run'), chdir: directory)
  end

  def with_history
    Dir.mktmpdir('publish-workflow-test') do |directory|
      git(directory, 'init', '-q')
      git(directory, 'config', 'user.name', 'Publish Workflow Test')
      git(directory, 'config', 'user.email', 'test@example.invalid')
      dockerfile = File.join(directory, 'Dockerfile')
      File.write(dockerfile, <<~DOCKERFILE)
        ARG CADDY_VERSION=2.11.3
        FROM caddy:${CADDY_VERSION}-builder AS builder
        FROM caddy:${CADDY_VERSION}-alpine
      DOCKERFILE
      git(directory, 'add', 'Dockerfile')
      git(directory, 'commit', '-qm', 'Tagged release')
      release = git(directory, 'rev-parse', 'HEAD')
      git(directory, 'tag', '-am', 'Release', RELEASE_TAG)

      File.write(dockerfile, <<~DOCKERFILE)
        ARG CADDY_VERSION=2.11.4
        FROM caddy:${CADDY_VERSION}-builder@sha256:#{'a' * 64} AS builder
        FROM caddy:${CADDY_VERSION}-alpine@sha256:#{'b' * 64}
      DOCKERFILE
      git(directory, 'commit', '-qam', 'Advance trunk')
      git(directory, 'update-ref', 'refs/remotes/origin/trunk', 'HEAD')
      off_trunk = git(directory, 'commit-tree', "#{release}^{tree}", '-p', release, '-m', 'Unmerged release')
      git(directory, 'tag', 'v2.11.2-alternet2', off_trunk)
      yield directory
    end
  end

  def git(directory, *arguments)
    output, status = Open3.capture2e('git', '-C', directory, *arguments)
    raise output unless status.success?

    output.strip
  end
end
