'use client';

import React, { useEffect, useLayoutEffect, useId, useRef } from 'react';
import { X } from 'lucide-react';
import { cn } from '@/lib/utils';

interface ModalProps {
    isOpen: boolean;
    onClose: () => void;
    title: string;
    subtitle?: string;
    children: React.ReactNode;
    maxWidth?: 'sm' | 'md' | 'lg' | 'xl' | '2xl' | '3xl' | '4xl';
    className?: string;
    hideHeader?: boolean;
    contentClassName?: string;
}

export function Modal({ isOpen, onClose, title, subtitle, children, maxWidth = 'xl', className, hideHeader = false, contentClassName }: ModalProps) {
    const dialogRef = useRef<HTMLDialogElement>(null);
    const titleId = useId();
    const subtitleId = useId();

    useLayoutEffect(() => {
        const element = dialogRef.current;
        if (!element) return;
        const opener = document.activeElement instanceof HTMLElement
            ? document.activeElement : null;

        if (isOpen && !element.open) {
            element.showModal();
        } else if (!isOpen && element.open) {
            element.close();
        }
        return () => {
            if (element.open) element.close();
            window.requestAnimationFrame(() => {
                const openDialogs = document.querySelectorAll('dialog[open]');
                const topDialog = openDialogs.item(openDialogs.length - 1);
                if (opener?.isConnected && (!topDialog || topDialog.contains(opener))) {
                    opener.focus({ preventScroll: true });
                }
            });
        };
    }, [isOpen]);

    useEffect(() => {
        const previousOverflow = document.body.style.overflow;
        if (isOpen) {
            document.body.style.overflow = 'hidden';
        }

        return () => {
            document.body.style.overflow = previousOverflow;
        };
    }, [isOpen]);

    const maxWidthClasses = {
        sm: 'max-w-sm',
        md: 'max-w-md',
        lg: 'max-w-lg',
        xl: 'max-w-xl',
        '2xl': 'max-w-2xl',
        '3xl': 'max-w-3xl',
        '4xl': 'max-w-4xl',
    };

    if (!isOpen) return null;

    return (
        <dialog
            ref={dialogRef}
            aria-labelledby={hideHeader ? undefined : titleId}
            aria-describedby={subtitle ? subtitleId : undefined}
            aria-label={hideHeader ? title : undefined}
            onCancel={(event) => {
                event.preventDefault();
                onClose();
            }}
            onClick={(event) => {
                if (event.target === event.currentTarget) onClose();
            }}
            className="fixed inset-0 z-[100] m-0 h-full max-h-none w-full max-w-none bg-transparent p-4 backdrop:bg-slate-950/55 sm:p-6"
        >
            <div
                className="flex min-h-full items-center justify-center"
                onClick={(event) => {
                    if (event.target === event.currentTarget) onClose();
                }}
            >
                <div className={cn(
                    'relative flex max-h-[calc(100dvh-3rem)] w-full flex-col overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-2xl dark:border-slate-700 dark:bg-slate-900',
                    maxWidthClasses[maxWidth],
                    className,
                )}>
                    {hideHeader ? (
                        <button
                            type="button"
                            onClick={onClose}
                            className="absolute right-4 top-4 z-10 flex h-10 w-10 items-center justify-center rounded-2xl border border-slate-100 bg-slate-50 transition-all hover:bg-slate-100 dark:border-slate-700 dark:bg-slate-800 dark:hover:bg-slate-700"
                            aria-label="닫기"
                        >
                            <X className="h-5 w-5 text-slate-400 dark:text-slate-300" />
                        </button>
                    ) : (
                        <div className="flex shrink-0 items-center justify-between border-b border-slate-100 bg-white p-6 dark:border-slate-800/60 dark:bg-[#0d1221] sm:p-8">
                            <div className="flex flex-col">
                                <h2 id={titleId} className="text-xl font-black leading-tight tracking-tighter text-slate-900 dark:text-white sm:text-2xl">
                                    {title}
                                </h2>
                                {subtitle && <p id={subtitleId} className="mt-1 text-[10px] font-black uppercase tracking-widest text-slate-400 dark:text-slate-500">{subtitle}</p>}
                            </div>
                            <button
                                type="button"
                                onClick={onClose}
                                className="group flex h-10 w-10 shrink-0 items-center justify-center rounded-xl border border-slate-100 bg-slate-50 transition-all hover:bg-slate-100 dark:border-slate-700 dark:bg-slate-800 dark:hover:bg-slate-700 sm:h-12 sm:w-12 sm:rounded-2xl"
                                aria-label="닫기"
                            >
                                <X className="h-5 text-slate-400 group-hover:text-slate-600 dark:group-hover:text-white sm:h-6" />
                            </button>
                        </div>
                    )}

                    <div className={cn('custom-scrollbar flex-1 overflow-y-auto p-6 sm:p-8', hideHeader && 'pt-6 sm:pt-6', contentClassName)}>
                        {children}
                    </div>
                </div>
            </div>
        </dialog>
    );
}
