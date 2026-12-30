import { ui } from '../language'
import { useState } from 'react'
import { Check, ChevronDown, Settings2 } from 'lucide-react'
import { Popover, PopoverContent, PopoverTrigger } from './ui/popover'
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from './ui/command'
import { useLazyFlipSide } from './model-selection'

export type Option = { id: string; name: string; group: string }

type Props = {
  models: Option[]
  selected: string
  disabled: boolean
  choose: (id: string) => void
  settings: () => void
  onOpen?: () => void
}

export function ModelSelector({ models, selected, disabled, choose, settings, onOpen }: Props) {
  const [open, setOpen] = useState(false)
  const { side, popupRef } = useLazyFlipSide(open, 'top' as const)
  const name = models.find((m) => m.id === selected)?.name || ui.choose
  const groups = new Map<string, Option[]>()
  for (const model of models) {
    if (!groups.has(model.group)) groups.set(model.group, [])
    groups.get(model.group)!.push(model)
  }
  return (
    <Popover open={open} onOpenChange={(next) => {
      if (next) onOpen?.()
      setOpen(next)
    }}>
      <PopoverTrigger
        type="button"
        disabled={disabled}
        className="model-trigger"
        aria-label={ui.current(name)}
        onKeyDown={(e) => {
          if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
            e.preventDefault()
            onOpen?.()
            setOpen(true)
          }
        }}
      >
        <span className="truncate">{name}</span>
        <ChevronDown size={14} />
      </PopoverTrigger>
      <PopoverContent
        ref={popupRef}
        side={side ?? 'top'}
        align="end"
        sideOffset={9}
        collisionPadding={10}
        className="picker"
        aria-label={ui.models}
        onCloseAutoFocus={(e) => {
          e.preventDefault()
          document.querySelector('textarea')?.focus()
        }}
      >
        <Command defaultValue={selected || undefined} label={ui.choose}>
          <CommandInput placeholder={ui.search} aria-label={ui.search} />
          <CommandList>
            <CommandEmpty>{models.length ? ui.noResults : ui.noModels}</CommandEmpty>
            {[...groups].map(([group, items]) => (
              <CommandGroup key={group} heading={group}>
                {items.map((model) => (
                  <CommandItem
                    key={model.id}
                    value={model.id}
                    keywords={[group, model.name]}
                    onSelect={() => {
                      choose(model.id)
                      setOpen(false)
                    }}
                  >
                    <span className="truncate">{model.name}</span>
                    {selected === model.id && <Check className="ml-auto" aria-label={ui.selected} />}
                  </CommandItem>
                ))}
              </CommandGroup>
            ))}
          </CommandList>
        </Command>
        <button
          type="button"
          className="settings"
          onClick={() => {
            setOpen(false)
            settings()
          }}
        >
          <Settings2 size={16} /> {ui.manage}
        </button>
      </PopoverContent>
    </Popover>
  )
}
