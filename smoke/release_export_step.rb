require 'yaml'

workflow = YAML.safe_load(File.read(ARGV.fetch(0)), aliases: true)
steps = workflow.fetch('jobs').fetch('release').fetch('steps')
matches = steps.select { |step| step['name'] == 'Export verified merchant bundle' }
abort 'Expected one release export step' unless matches.length == 1
print matches.first.fetch('run')
