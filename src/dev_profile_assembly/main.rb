# frozen_string_literal: true

require 'sketchup.rb'

module DevName
  module ProfileAssembly
    Sketchup.require 'dev_profile_assembly/core/schema/profile_spec'
    Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec'
    Sketchup.require 'dev_profile_assembly/core/schema/attribute_store'
    Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor'
    Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep'
    Sketchup.require 'dev_profile_assembly/core/geometry/path_sampler'
    Sketchup.require 'dev_profile_assembly/core/geometry/component_placer'
    Sketchup.require 'dev_profile_assembly/core/geometry/span_builder'
    Sketchup.require 'dev_profile_assembly/core/geometry/face_profile_extractor'
    Sketchup.require 'dev_profile_assembly/core/library/preset_store'
    Sketchup.require 'dev_profile_assembly/core/builder'
    Sketchup.require 'dev_profile_assembly/core/assembly_builder'
    Sketchup.require 'dev_profile_assembly/ui/tools/path_draw_tool'

    base_dir = __dir__.dup.force_encoding('UTF-8')
    dialog_rb = File.join(base_dir, 'ui', 'dialog_controller.rb')
    dialog_rbe = File.join(base_dir, 'ui', 'dialog_controller.rbe')
    if File.exist?(dialog_rb) || File.exist?(dialog_rbe)
      Sketchup.require 'dev_profile_assembly/ui/dialog_controller'
    end

    unless file_loaded?(__FILE__)
      cmd = ::UI::Command.new('Profile Builder...') do
        if defined?(DevName::ProfileAssembly::UI::DialogController)
          DevName::ProfileAssembly::UI::DialogController.show
        else
          ::UI.messagebox('Profile Builder UI is not yet available.')
        end
      end
      cmd.tooltip = 'Open Profile Assembly Builder'
      cmd.status_bar_text = 'Build a parametric profile along selected edges.'
      cmd.menu_text = 'Profile Builder...'

      icon_name = Sketchup.platform == :platform_osx ? 'profile_assembly.pdf' : 'profile_assembly.svg'
      icon_path = File.join(base_dir, 'assets', 'icons', icon_name)
      if File.exist?(icon_path)
        cmd.small_icon = icon_path
        cmd.large_icon = icon_path
      end

      ::UI.menu('Extensions').add_submenu('Profile Assembly').add_item(cmd)
      toolbar = ::UI::Toolbar.new('Profile Assembly')
      toolbar.add_item(cmd)
      if toolbar.get_last_state == TB_NEVER_SHOWN
        toolbar.show
      else
        toolbar.restore
      end
      file_loaded(__FILE__)
    end
  end
end
