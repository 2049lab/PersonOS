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
  const name = models.find((m) => m.id === selected)?.name || '选择模型'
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
        aria-label={'选择模型，当前为' + name}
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
        aria-label="模型和本机 Agent"
        onCloseAutoFocus={(e) => {
          e.preventDefault()
          document.querySelector('textarea')?.focus()
        }}
      >
        <Command defaultValue={selected || undefined} label="选择模型">
          <CommandInput placeholder="搜索模型或 Agent" aria-label="搜索模型或 Agent" />
          <CommandList>
            <CommandEmpty>{models.length ? '没有匹配的结果' : '暂无可用模型'}</CommandEmpty>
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
                    {selected === model.id && <Check className="ml-auto" aria-label="已选中" />}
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
          <Settings2 size={16} /> 管理模型
        </button>
      </PopoverContent>
    </Popover>
  )
}
