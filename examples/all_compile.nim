import animation_demo
import carousel_demo
import "7gui/cells"
import "7gui/circle_drawer"
import "7gui/counter"
import "7gui/crud"
import "7gui/flight_booker"
import "7gui/temperature_converter"
import "7gui/timer"
import box_demo
import button_counter
import button_demo
import canvas_demo
import cascading_demo
import checkbox_demo
import combo_scroll_demo
import combobox_demo
import collectionview_demo
import constraint_playground_demo
import controls_showcase
import css_theme_demo
import declarative_drag_demo
import direct_views_demo
import direct_collection_demo
import direct_lifetimes_demo
import direct_text_binding/[direct_text_binding_demo, direct_text_binding_signal_demo]
import documenttabs_demo
import document_workspace_demo
import filter_row
import font_fallback_demo
import form_editors/[form_editors_protocol, form_editors_procs]
import grid_preferences
import hello
import "../apps/fixpoint/fixpoint"
import html_ui/html_ui_demo
when defined(features.merenda.nifDemo):
  import nif_ui/[nif_ui_demo, nif_shorthand_demo]
import image_resources_demo
import ios/tally
import layout_showcase
import matrix_demo
import markdown_viewer_demo
import menu_demo
import merenda_settings_demo
import modelcontrollers_demo
import monotext_demo
import outline_demo
import panel_demo
import preferences_demo
import progress_indicator_demo
import quick_start
import radio_demo
import merenda/tekton
import resource_ui_demo
import scrollview_demo
import splitview_demo
import svg_viewer_demo
import stepper_demo
import table_demo
import tabview_demo
when defined(features.merenda.terminal) or defined(features.merenda.kosmo):
  import terminal_demo
import texteditor_demo
import textfield_demo
import threadpool_long_work_demo
import todo/[todo_basic, todo_stack_drag, todo_table]
import two_document_direct
import
  uploads/[upload_form_direct_demo, upload_form_mvc_demo, upload_form_reactive_mvc_demo]
import treeview_demo
import view_inspector_demo
import viewcontroller_demo
import window_effects_demo
