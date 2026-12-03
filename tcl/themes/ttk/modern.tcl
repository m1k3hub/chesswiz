# ======================================================================
# Modern Light ttk theme for Chesswiz
# ======================================================================
# Crisp flat surfaces (#f6f8fa / #ffffff), hairline borders (#d0d7de),
# charcoal ink (#1f2328), and royal-blue focus/selection accents (#2563eb).
# Make sure that this file will be encoded in UTF-8.

namespace eval ::ttk::theme::modern {

variable version 1.0

array set colors {
	-frame			"#f6f8fa"
	-surface		"#ffffff"
	-lighter		"#ffffff"
	-dark			"#d0d7de"
	-darker			"#bcc4ce"
	-darkest		"#94a3b8"
	-control		"#ffffff"
	-activebg		"#eaeef2"
	-pressedbg		"#dde3ea"
	-disabledbg		"#f1f5f9"
	-disabledfg		"#8c959f"
	-field			"#ffffff"
	-foreground		"#1f2328"
	-muted			"#57606a"
	-selectbg		"#2563eb"
	-selectfg		"#ffffff"
	-tabbg			"#eef2f6"
	-tabborder		"#d0d7de"
	-focuscolor		"#2563eb"
	-accent			"#2563eb"
	-accenthover	"#1d4ed8"
	-trough			"#e2e8f0"
}

ttk::style theme create modern -parent clam -settings {
	ttk::style configure "." \
		-background $colors(-frame) \
		-foreground $colors(-foreground) \
		-bordercolor $colors(-tabborder) \
		-darkcolor $colors(-dark) \
		-lightcolor $colors(-lighter) \
		-troughcolor $colors(-trough) \
		-selectbackground $colors(-selectbg) \
		-selectforeground $colors(-selectfg) \
		-selectborderwidth 0 \
		-font TkDefaultFont \
		;

	ttk::style map "." \
		-background [list disabled $colors(-disabledbg) active $colors(-activebg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-selectbackground [list !focus $colors(-activebg)] \
		-selectforeground [list !focus $colors(-foreground)] \
		;

	# Flat modern buttons with hairline border and crisp hover/focus states
	ttk::style configure TButton \
		-anchor center \
		-width -9 \
		-padding {8 2} \
		-relief solid \
		-borderwidth 1 \
		-background $colors(-control) \
		-foreground $colors(-foreground) \
		-bordercolor $colors(-tabborder) \
		-lightcolor $colors(-lighter) \
		-darkcolor $colors(-dark) \
		;
	ttk::style map TButton \
		-background [list \
			disabled $colors(-disabledbg) \
			pressed $colors(-pressedbg) \
			active $colors(-activebg) \
		] \
		-foreground [list \
			disabled $colors(-disabledfg) \
			active $colors(-foreground) \
		] \
		-bordercolor [list \
			focus $colors(-focuscolor) \
			active $colors(-darker) \
		] \
		;

	ttk::style configure Toolbutton \
		-anchor center \
		-padding {5 3} \
		-relief flat \
		-background $colors(-frame) \
		-foreground $colors(-foreground) \
		;
	ttk::style map Toolbutton \
		-relief [list \
			disabled flat \
			selected solid \
			pressed sunken \
			active flat \
		] \
		-background [list \
			disabled $colors(-frame) \
			pressed $colors(-pressedbg) \
			selected $colors(-activebg) \
			active $colors(-activebg) \
		] \
		-foreground [list \
			disabled $colors(-disabledfg) \
			active $colors(-foreground) \
		] \
		;

	# Checkbuttons & Radiobuttons
	ttk::style configure TCheckbutton \
		-indicatorbackground $colors(-field) \
		-indicatorforeground $colors(-accent) \
		-indicatormargin {2 2 6 2} \
		-padding {3 2} \
		-background $colors(-frame) \
		-foreground $colors(-foreground) \
		;
	ttk::style configure TRadiobutton \
		-indicatorbackground $colors(-field) \
		-indicatorforeground $colors(-accent) \
		-indicatormargin {2 2 6 2} \
		-padding {3 2} \
		-background $colors(-frame) \
		-foreground $colors(-foreground) \
		;
	ttk::style map TCheckbutton \
		-background [list disabled $colors(-frame) active $colors(-activebg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-indicatorbackground [list \
			pressed $colors(-pressedbg) \
			disabled $colors(-disabledbg) \
		] \
		;
	ttk::style map TRadiobutton \
		-background [list disabled $colors(-frame) active $colors(-activebg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-indicatorbackground [list \
			pressed $colors(-pressedbg) \
			disabled $colors(-disabledbg) \
		] \
		;

	# Menubutton
	ttk::style configure TMenubutton \
		-padding {8 4} \
		-relief flat \
		-background $colors(-frame) \
		-foreground $colors(-foreground) \
		;
	ttk::style map TMenubutton \
		-background [list \
			disabled $colors(-disabledbg) \
			pressed $colors(-pressedbg) \
			active $colors(-activebg) \
		] \
		;

	# Entries, Comboboxes & Spinboxes
	ttk::style configure TEntry \
		-padding {5 2} \
		-fieldbackground $colors(-field) \
		-foreground $colors(-foreground) \
		-insertcolor $colors(-foreground) \
		-bordercolor $colors(-tabborder) \
		-lightcolor $colors(-field) \
		-darkcolor $colors(-tabborder) \
		;
	ttk::style map TEntry \
		-fieldbackground [list readonly $colors(-disabledbg) disabled $colors(-disabledbg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-bordercolor [list focus $colors(-focuscolor)] \
		;

	ttk::style configure TCombobox \
		-padding {5 2} \
		-fieldbackground $colors(-field) \
		-background $colors(-control) \
		-foreground $colors(-foreground) \
		-arrowcolor $colors(-muted) \
		-bordercolor $colors(-tabborder) \
		;
	ttk::style map TCombobox \
		-fieldbackground [list readonly $colors(-field) disabled $colors(-disabledbg)] \
		-background [list active $colors(-activebg) pressed $colors(-pressedbg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-bordercolor [list focus $colors(-focuscolor)] \
		;

	ttk::style configure TSpinbox \
		-padding {4 3} \
		-fieldbackground $colors(-field) \
		-background $colors(-control) \
		-foreground $colors(-foreground) \
		-arrowcolor $colors(-muted) \
		-bordercolor $colors(-tabborder) \
		;
	ttk::style map TSpinbox \
		-fieldbackground [list readonly $colors(-disabledbg) disabled $colors(-disabledbg)] \
		-foreground [list disabled $colors(-disabledfg)] \
		-bordercolor [list focus $colors(-focuscolor)] \
		;

	# Notebook Tabs
	ttk::style configure TNotebook \
		-background $colors(-frame) \
		-bordercolor $colors(-tabborder) \
		-tabmargins {2 2 2 0} \
		;
	ttk::style configure TNotebook.Tab \
		-padding {10 5} \
		-background $colors(-tabbg) \
		-foreground $colors(-muted) \
		-bordercolor $colors(-tabborder) \
		;
	ttk::style map TNotebook.Tab \
		-background [list selected $colors(-surface) active $colors(-activebg)] \
		-foreground [list selected $colors(-foreground) active $colors(-foreground)] \
		-expand [list selected {1 1 1 0}] \
		;

	# Labelframes
	ttk::style configure TLabelframe \
		-background $colors(-frame) \
		-bordercolor $colors(-tabborder) \
		-relief solid \
		-borderwidth 1 \
		;
	ttk::style configure TLabelframe.Label \
		-background $colors(-frame) \
		-foreground $colors(-muted) \
		;

	# Progressbar & Scrollbar
	ttk::style configure TProgressbar \
		-background $colors(-accent) \
		-troughcolor $colors(-trough) \
		-bordercolor $colors(-trough) \
		-lightcolor $colors(-accent) \
		-darkcolor $colors(-accent) \
		-thickness 10 \
		;

	ttk::style configure TScrollbar \
		-background $colors(-darker) \
		-troughcolor $colors(-frame) \
		-bordercolor $colors(-frame) \
		-arrowcolor $colors(-muted) \
		-gripcount 0 \
		-width 11 \
		;
	ttk::style map TScrollbar \
		-background [list active $colors(-darkest) pressed $colors(-muted)] \
		;

	# Treeview & Headings
	ttk::style configure Heading \
		-padding {6 4} \
		-relief flat \
		-background $colors(-tabbg) \
		-foreground $colors(-foreground) \
		-bordercolor $colors(-tabborder) \
		;
	ttk::style map Heading \
		-background [list active $colors(-activebg) pressed $colors(-pressedbg)] \
		;

	ttk::style configure Treeview \
		-background $colors(-field) \
		-fieldbackground $colors(-field) \
		-foreground $colors(-foreground) \
		-bordercolor $colors(-tabborder) \
		-rowheight 23 \
		;
	ttk::style map Treeview \
		-background [list disabled $colors(-disabledbg) selected $colors(-selectbg)] \
		-foreground [list disabled $colors(-disabledfg) selected $colors(-selectfg)] \
		;
	foreach style {Row Item Cell} {
		ttk::style configure $style \
			-background $colors(-field) \
			-fieldbackground $colors(-field) \
			-foreground $colors(-foreground) \
			;
		ttk::style map $style \
			-background [list disabled $colors(-disabledbg) selected $colors(-selectbg)] \
			-foreground [list disabled $colors(-disabledfg) selected $colors(-selectfg)] \
			;
	}

	# Frame, Label, Panedwindow, Separator
	ttk::style configure TFrame -background $colors(-frame)
	ttk::style configure TLabel -background $colors(-frame) -foreground $colors(-foreground)
	ttk::style map TLabel -foreground [list disabled $colors(-disabledfg)]
	ttk::style configure TPanedwindow -background $colors(-frame)
	ttk::style configure Sash \
		-sashthickness 5 \
		-gripcount 0 \
		-background $colors(-frame) \
		-lightcolor $colors(-frame) \
		-darkcolor $colors(-tabborder) \
		;
	ttk::style configure TSeparator -background $colors(-tabborder)
	ttk::style configure TSizegrip -background $colors(-frame)
}

} ;# namespace ::ttk::theme::modern

# vi:set ts=3 sw=3:
