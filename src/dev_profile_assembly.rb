# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module DevName
  module ProfileAssembly
    unless file_loaded?(__FILE__)
      ex = SketchupExtension.new('Profile Assembly', 'dev_profile_assembly/main')
      ex.description = 'Parametric Profile Assembly extension for SketchUp.'
      ex.version     = '0.1.0'
      ex.copyright   = '2026 DevName'
      ex.creator     = 'DevName'
      Sketchup.register_extension(ex, true)
      file_loaded(__FILE__)
    end
  end
end
