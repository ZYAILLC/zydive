// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// The commands the acting model may write. Every line here must parse
    /// with `CommandParser.parse` once its placeholders are filled in.
    static func executeCommands(_ space: CoordinateSpace) -> String {
        #"""
        Commands (\#(coordinates(space))):
        move X Y
        click X Y [left|right|middle] [xN]
        double X Y
        drag X1 Y1 X2 Y2
        scroll X Y DX DY          (DY > 0 scrolls down by about DY pixels)
        type "text"               (types into the focused field; \n for newline)
        press KEY[+KEY]           (e.g. press cmd+l, press return, press cmd+shift+t)
        hold KEY | release KEY    (modifiers only, release what you hold)
        hold mouse [left|right|middle] | release mouse   (press or release a button at the pointer; move while held drags)
        open "https://example.com" or open "mailto:user@example.com" (draft only, never sends; encode spaces as %20)
        open "Name"               (open an app or folder, or switch to an app: open "Safari")
        copy X Y W H              (copy that part of the screenshot to the clipboard as a picture; paste it with press cmd+v)
        wait MS                   (max 10000)
        inspect X Y W H           (zoom into a region; you get it next turn)
        say "short reply"         (spoken/printed to the user, keep it brief)
        ask "question" "option 1" "option 2"   (a choice only the user can make: 2 to 4 short options, or none; then stop)
        plan "step 1" "step 2"    (first reply only: 1 to 6 short steps, shown to the user)
        task done N               (step N of your plan is finished)
        note "text"               (remember something for later turns)
        done "summary"            (the whole task is complete)

        """#
    }
}
