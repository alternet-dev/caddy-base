require 'json'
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

  def test_release_tag_must_also_be_a_valid_image_tag
    Dir.mktmpdir('publish-tag-test') do |directory|
      ['2.11.4-alternet+1', '2.11.4-alternet/1', '.2.11.4-alternet1',
       '-2.11.4-alternet1', "2.11.4-alternet#{'a' * 114}"].each do |image_tag|
        ref = "refs/tags/v#{image_tag}"
        assert system('git', 'check-ref-format', ref), "expected a valid Git ref: #{ref}"
        output, status = run_resolver(directory, 'push', ref)
        refute status.success?, "expected a valid Git ref with an invalid image tag to fail: #{ref}"
        assert_match(/invalid Docker image tag/, output)
      end

      image_tag = "2.11.4-alternet#{'a' * 113}"
      assert_equal 128, image_tag.length
      outputs = resolve_tag(directory, 'push', "refs/tags/v#{image_tag}")
      assert_equal image_tag, outputs.fetch('image_tag')
    end
  end

  def test_trunk_ancestry_is_required_before_building
    check = STEPS.find { |entry| entry['name'] == 'Verify release tag' }
    assert check, 'the publish workflow must verify that the tag is on trunk'
    assert_operator STEPS.index(check), :>, STEPS.index(step('Checkout'))
    ['Log in to GHCR', 'Build and push'].each do |name|
      assert_operator STEPS.index(check), :<, STEPS.index(step(name)), "the release check must run before #{name}"
    end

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

    bases = base_image_references
    refute_empty bases
    bases.each { |base| assert_match(/@sha256:[0-9a-f]{64}\z/, base) }
  end

  def test_pinned_base_images_cover_every_release_platform
    platforms = step('Build and push').fetch('with').fetch('platforms').split(',')
    base_image_references.each do |base|
      output, error, status = Open3.capture3('docker', 'buildx', 'imagetools', 'inspect', '--raw', base)
      assert status.success?, "could not inspect #{base}: #{error}"
      manifest = JSON.parse(output)
      available = manifest.fetch('manifests', []).map do |entry|
        platform = entry.fetch('platform', {})
        "#{platform['os']}/#{platform['architecture']}"
      end
      assert_empty platforms - available, "#{base} must contain #{platforms.join(' and ')}"
    end
  end

  private

  def step(name)
    STEPS.find { |entry| entry['name'] == name } || flunk("missing workflow step #{name}")
  end

  def resolve_tag(directory, event, ref = 'refs/heads/trunk', commit = '')
    output, status = run_resolver(directory, event, ref, commit)
    assert status.success?, output
    File.readlines(File.join(directory, 'outputs'), chomp: true).map { |line| line.split('=', 2) }.to_h
  end

  def run_resolver(directory, event, ref, commit = '')
    env = {
      'GITHUB_EVENT_NAME' => event, 'GITHUB_REF' => ref, 'GITHUB_SHA' => commit,
      'INPUT_TAG' => event == 'workflow_dispatch' ? RELEASE_TAG : '',
      'GITHUB_OUTPUT' => File.join(directory, 'outputs')
    }
    Open3.capture2e(env, 'bash', '-e', '-c', step('Resolve tag').fetch('run'), chdir: directory)
  end

  def base_image_references
    dockerfile = File.read(File.join(ROOT, 'Dockerfile'))
    defaults = dockerfile.scan(/^\s*ARG\s+(\w+)=(\S+)/i).to_h
    dockerfile.scan(/^\s*FROM\s+(?:--platform=\S+\s+)?(\S+)/i).flatten.map do |base|
      base.gsub(/\$\{(\w+)\}/) { defaults.fetch(Regexp.last_match(1)) }
    end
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
        ARG BASE=caddy
        ARG CADDY_VERSION=2.11.4
        ARG BUILDER_DIGEST=sha256:#{'a' * 64}
        ARG RUNTIME_DIGEST=sha256:#{'b' * 64}
        FROM ${BASE}:${CADDY_VERSION}-builder@${BUILDER_DIGEST} AS builder
        FROM ${BASE}:${CADDY_VERSION}-alpine@${RUNTIME_DIGEST}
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
